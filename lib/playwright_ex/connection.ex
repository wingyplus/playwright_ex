defmodule PlaywrightEx.Connection do
  @moduledoc """
  A connection to one Playwright driver process.

  The connection owns the transport and implements the RPC layer of the
  Playwright protocol:

    * **Calls** - `{id, guid, method, params, metadata}` is sent; the caller
      is blocked until `{id, result}` or `{id, error}` comes back.
    * **Object lifecycle** - the server announces remote objects with
      `__create__`, moves them with `__adopt__` and removes a whole subtree
      with `__dispose__`. The connection keeps the registry in an ETS
      table (see `PlaywrightEx.ChannelOwner` for the row layout).
    * **Events** - any other server message is an event on an object. It
      first updates the object's derived state
      (`c:PlaywrightEx.ChannelOwner.handle_event/3`), then is forwarded to the
      processes subscribed to that guid as `{:playwright, guid, event, params}`.

  Messages are processed strictly in arrival order. The server always sends
  `__create__` for an object before the response that refers to it, so by the
  time a call returns, every guid in its result is already registered.

  Before a result or event reaches the caller, every `{"guid": g}` reference
  to a known object is replaced with its handle struct (`%PlaywrightEx.Page{}`
  and so on). Everything else stays as plain maps with string keys.

  The ETS table is `:protected`: only the connection writes it, and any
  process can read it. It is deleted when the connection stops.

  If the driver exits, every pending call returns an error and the
  connection stops with `{:shutdown, {:driver_exited, status}}`.
  """

  use GenServer

  require Logger

  alias PlaywrightEx.Error

  @root_guid ""

  alias PlaywrightEx.ChannelOwner

  @typedoc "A remote object's registry row, as returned by `get_object/2`."
  @type remote_object :: %{
          guid: String.t(),
          type: String.t(),
          parent: String.t() | nil,
          seq: non_neg_integer(),
          initializer: map(),
          state: map()
        }

  ## Client API

  @doc """
  Starts a connection and spawns the driver.

  ## Options

    * `:transport` - `{module, opts}`, defaults to
      `{PlaywrightEx.Transport.Port, opts}`, so the `PlaywrightEx.Transport.Port`
      options (`:driver_path`, `:node_path`, `:env`) can be given directly.
    * `:sdk_language` - sent in `initialize`. The driver only accepts
      `"javascript"`, `"python"`, `"java"` or `"csharp"`. Defaults to
      `"javascript"`. It affects things like the language that codegen and
      error messages use.
    * `:name` - an optional process name.
  """
  def start_link(opts \\ []) do
    {gen_opts, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, gen_opts)
  end

  @doc """
  Like `start_link/1`, but not linked. A driver that cannot be started
  returns `{:error, reason}` without an exit signal to the caller.
  """
  def start(opts \\ []) do
    {gen_opts, opts} = Keyword.split(opts, [:name])
    GenServer.start(__MODULE__, opts, gen_opts)
  end

  @doc """
  Performs the `initialize` handshake.

  Returns the `%PlaywrightEx.Playwright{}` handle.
  """
  @spec initialize(GenServer.server()) :: {:ok, struct()} | {:error, Error.t()}
  def initialize(conn) do
    sdk_language = GenServer.call(conn, :sdk_language)

    with {:ok, %{"playwright" => playwright}} <-
           send_message(conn, @root_guid, "initialize", %{"sdkLanguage" => sdk_language}) do
      {:ok, playwright}
    end
  end

  @doc """
  Calls `method` on the remote object `guid` and waits for the response.

  ## Options

    * `:timeout` - milliseconds, sent to the server as `metadata.timeout`.
      The server enforces it and returns a `TimeoutError`. If omitted, the
      server applies no timeout of its own.
    * `:title` - a human-readable title for the call, shown in traces.
    * `:internal` - mark the call as internal (hidden from traces/logs).
    * `:location` - `%{"file" => ..., "line" => ..., "column" => ...}`.

  `nil` values are left out, so `timeout: nil` means "no timeout".

  The local call waits indefinitely: timeouts are the server's job, and if
  the driver dies or the connection stops, the call returns an error. A call
  without `:timeout` that never completes on the server side blocks forever.
  The API layer follows the JS client: calls that wait for something (goto,
  screenshot, launch) get a default timeout, and calls the JS client sends
  with `kNoTimeout` (newContext, newPage, title, close) get none.

  The message is JSON-encoded in the calling process, so params that cannot
  be encoded raise here without affecting the connection.
  """
  @spec send_message(GenServer.server(), String.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, Error.t()}
  def send_message(conn, guid, method, params \\ %{}, opts \\ []) do
    # Everything except the id, which the connection assigns.
    body = [
      ~s("guid":),
      JSON.encode_to_iodata!(guid),
      ~s(,"method":),
      JSON.encode_to_iodata!(method),
      ~s(,"params":),
      JSON.encode_to_iodata!(params),
      ~s(,"metadata":),
      JSON.encode_to_iodata!(metadata(opts)),
      "}"
    ]

    GenServer.call(conn, {:send, body}, :infinity)
  end

  @doc "Returns the registry row for `guid`, or `nil`. Mostly for debugging."
  @spec get_object(GenServer.server(), String.t()) :: remote_object() | nil
  def get_object(conn, guid) do
    case :ets.lookup(table(conn), guid) do
      [{guid, type, parent, seq, initializer, state}] ->
        %{
          guid: guid,
          type: type,
          parent: parent,
          seq: seq,
          initializer: initializer,
          state: state
        }

      [] ->
        nil
    end
  end

  @doc "The connection's object table."
  @spec table(GenServer.server()) :: :ets.tid()
  def table(conn), do: GenServer.call(conn, :table)

  @doc """
  Subscribes the calling process to the events of the remote object `guid`.

  The subscriber receives `{:playwright, guid, event, params}` for every
  event, and a final `{:playwright, guid, "__dispose__", params}` when the
  object is disposed. After that, the subscription is removed.

  Returns `{:error, :unknown_object}` if `guid` is not (or no longer)
  registered, since such a subscription would never receive anything.
  """
  @spec subscribe(GenServer.server(), String.t()) :: :ok | {:error, :unknown_object}
  def subscribe(conn, guid), do: GenServer.call(conn, {:subscribe, guid, self()})

  @doc "Removes the calling process's subscription to `guid`."
  @spec unsubscribe(GenServer.server(), String.t()) :: :ok
  def unsubscribe(conn, guid), do: GenServer.call(conn, {:unsubscribe, guid, self()})

  @doc "Closes the driver and stops the connection."
  def stop(conn), do: GenServer.stop(conn)

  defp metadata(opts) do
    opts
    |> Keyword.take([:timeout, :title, :internal, :location])
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)
  end

  ## Server

  @impl true
  def init(opts) do
    {sdk_language, opts} = Keyword.pop(opts, :sdk_language, "javascript")

    {{transport, transport_opts}, _opts} =
      Keyword.pop(opts, :transport, {PlaywrightEx.Transport.Port, opts})

    case transport.open(transport_opts) do
      {:ok, transport_state} ->
        table = :ets.new(__MODULE__, [:set, :protected, read_concurrency: true])
        :ets.insert(table, {@root_guid, "Root", nil, 0, %{}, %{}})

        {:ok,
         %{
           transport: transport,
           transport_state: transport_state,
           sdk_language: sdk_language,
           next_id: 1,
           pending: %{},
           table: table,
           next_seq: 1,
           children: %{},
           subscribers: %{},
           monitors: %{}
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call(:sdk_language, _from, state), do: {:reply, state.sdk_language, state}

  def handle_call({:send, body}, from, state) do
    id = state.next_id
    message = [~s({"id":), Integer.to_string(id), ",", body]
    transport_state = state.transport.send_message(state.transport_state, message)

    {:noreply,
     %{
       state
       | next_id: id + 1,
         transport_state: transport_state,
         pending: Map.put(state.pending, id, from)
     }}
  end

  def handle_call(:table, _from, state), do: {:reply, state.table, state}

  def handle_call({:subscribe, guid, pid}, _from, state) do
    if :ets.member(state.table, guid) do
      monitors = Map.put_new_lazy(state.monitors, pid, fn -> Process.monitor(pid) end)
      subscribers = Map.update(state.subscribers, guid, MapSet.new([pid]), &MapSet.put(&1, pid))
      {:reply, :ok, %{state | subscribers: subscribers, monitors: monitors}}
    else
      {:reply, {:error, :unknown_object}, state}
    end
  end

  def handle_call({:unsubscribe, guid, pid}, _from, state) do
    subscribers =
      case Map.fetch(state.subscribers, guid) do
        {:ok, pids} -> put_or_delete(state.subscribers, guid, MapSet.delete(pids, pid))
        :error -> state.subscribers
      end

    {:reply, :ok, release_monitors(%{state | subscribers: subscribers}, [pid])}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.fetch(state.monitors, pid) do
      {:ok, ^ref} ->
        subscribers =
          Enum.reduce(state.subscribers, state.subscribers, fn {guid, pids}, acc ->
            put_or_delete(acc, guid, MapSet.delete(pids, pid))
          end)

        {:noreply, %{state | subscribers: subscribers, monitors: Map.delete(state.monitors, pid)}}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info(msg, state) do
    case state.transport.handle_info(msg, state.transport_state) do
      {:messages, payloads, transport_state} ->
        state = %{state | transport_state: transport_state}
        {:noreply, Enum.reduce(payloads, state, &dispatch(JSON.decode!(&1), &2))}

      {:exit, reason, transport_state} ->
        {:stop, {:shutdown, reason}, %{state | transport_state: transport_state}}

      :ignore ->
        Logger.debug("PlaywrightEx.Connection: unexpected message #{inspect(msg)}")
        {:noreply, state}
    end
  end

  @impl true
  def terminate(reason, state) do
    error = %Error{
      name: "TargetClosedError",
      message: "Playwright connection closed: #{inspect(reason)}"
    }

    Enum.each(state.pending, fn {_id, from} -> GenServer.reply(from, {:error, error}) end)
    state.transport.close(state.transport_state)
  end

  ## Dispatch

  # Response to a call.
  defp dispatch(%{"id" => id} = message, state) do
    case Map.pop(state.pending, id) do
      {nil, _} ->
        Logger.warning("PlaywrightEx.Connection: response for unknown call id #{id}")
        state

      {from, pending} ->
        reply =
          if Map.has_key?(message, "error"),
            do: {:error, Error.from_response(message)},
            else: {:ok, resolve(Map.get(message, "result") || %{}, state)}

        GenServer.reply(from, reply)
        %{state | pending: pending}
    end
  end

  defp dispatch(%{"guid" => parent, "method" => "__create__", "params" => params}, state) do
    %{"guid" => guid, "type" => type} = params

    initializer = Map.get(params, "initializer") || %{}
    object_state = ChannelOwner.init_state(type, initializer)
    :ets.insert(state.table, {guid, type, parent, state.next_seq, initializer, object_state})

    %{
      state
      | next_seq: state.next_seq + 1,
        children: Map.update(state.children, parent, MapSet.new([guid]), &MapSet.put(&1, guid))
    }
  end

  defp dispatch(
         %{"guid" => new_parent, "method" => "__adopt__", "params" => %{"guid" => guid}},
         state
       ) do
    case :ets.lookup_element(state.table, guid, 3, :unknown) do
      :unknown ->
        Logger.warning("PlaywrightEx.Connection: cannot adopt unknown object #{guid}")
        state

      old_parent ->
        :ets.update_element(state.table, guid, {3, new_parent})

        children =
          state.children
          |> Map.update(old_parent, MapSet.new(), &MapSet.delete(&1, guid))
          |> Map.update(new_parent, MapSet.new([guid]), &MapSet.put(&1, guid))

        %{state | children: children}
    end
  end

  defp dispatch(%{"guid" => guid, "method" => "__dispose__"} = message, state) do
    params = Map.get(message, "params") || %{}

    case :ets.lookup_element(state.table, guid, 3, :unknown) do
      :unknown ->
        state

      parent ->
        subscribers_before = state.subscribers
        state = dispose_tree(guid, params, state)

        # Processes whose only subscriptions were in the disposed subtree.
        dropped =
          for {g, pids} <- subscribers_before,
              not Map.has_key?(state.subscribers, g),
              pid <- pids,
              uniq: true,
              do: pid

        state = release_monitors(state, dropped)

        %{
          state
          | children: Map.update(state.children, parent, MapSet.new(), &MapSet.delete(&1, guid))
        }
    end
  end

  # Event on an object.
  defp dispatch(%{"guid" => guid, "method" => event} = message, state) do
    params = Map.get(message, "params") || %{}

    case :ets.lookup(state.table, guid) do
      [{^guid, type, _parent, _seq, _initializer, object_state}] ->
        new_state = ChannelOwner.handle_event(type, object_state, event, params)
        if new_state != object_state, do: :ets.update_element(state.table, guid, {6, new_state})

      [] ->
        :ok
    end

    if Map.has_key?(state.subscribers, guid),
      do: notify(state, guid, event, resolve(params, state))

    state
  end

  defp dispose_tree(guid, params, state) do
    {children, all_children} = Map.pop(state.children, guid, MapSet.new())

    state =
      Enum.reduce(children, %{state | children: all_children}, &dispose_tree(&1, params, &2))

    notify(state, guid, "__dispose__", params)

    :ets.delete(state.table, guid)
    %{state | subscribers: Map.delete(state.subscribers, guid)}
  end

  # Replaces {"guid": g} references to known objects with handle structs.
  defp resolve(%{"guid" => guid} = ref, state) when map_size(ref) == 1 and is_binary(guid) do
    case :ets.lookup_element(state.table, guid, 2, nil) do
      nil -> ref
      type -> ChannelOwner.wrap(type, guid, self(), state.table)
    end
  end

  defp resolve(map, state) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {k, v} -> {k, resolve(v, state)} end)

  defp resolve(list, state) when is_list(list), do: Enum.map(list, &resolve(&1, state))
  defp resolve(other, _state), do: other

  defp notify(state, guid, event, params) do
    for pid <- Map.get(state.subscribers, guid, []) do
      send(pid, {:playwright, guid, event, params})
    end

    :ok
  end

  # Demonitors every pid in `pids` that no longer subscribes to anything.
  defp release_monitors(state, pids) do
    subscribed = state.subscribers |> Map.values() |> Enum.reduce(MapSet.new(), &MapSet.union/2)

    monitors =
      Enum.reduce(pids, state.monitors, fn pid, monitors ->
        case Map.fetch(monitors, pid) do
          {:ok, ref} ->
            if MapSet.member?(subscribed, pid) do
              monitors
            else
              Process.demonitor(ref, [:flush])
              Map.delete(monitors, pid)
            end

          :error ->
            monitors
        end
      end)

    %{state | monitors: monitors}
  end

  defp put_or_delete(map, key, set) do
    if MapSet.size(set) == 0, do: Map.delete(map, key), else: Map.put(map, key, set)
  end
end
