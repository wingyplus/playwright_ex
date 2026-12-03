defmodule PlaywrightEx.ChannelOwner do
  @moduledoc """
  Base of the object layer: every remote object is a struct handle.

  A handle is `%Type{guid, connection, table}`. It holds no state itself. What
  the server has told us about the object lives in the connection's ETS table,
  one row per object:

      {guid, type, parent_guid, seq, initializer, state}

  * `initializer` - the immutable snapshot sent with `__create__`.
  * `state` - derived mutable state (a frame's URL, whether a page is closed),
    built by the type module's `init_state/1` and updated by `handle_event/3`
    on every event, whether or not anyone is subscribed.
  * `seq` - creation order, so lists like `BrowserContext.pages/1` keep the
    order in which the server created the objects.

  Reads go straight to ETS from the calling process, so accessors such as
  `PlaywrightEx.Page.url/1` never go through the connection process.

  ## Disposed objects

  When the server disposes an object (e.g. a page after `close`), its row is
  removed. Accessors then fall back to "gone" values: `closed?/1` is `true`,
  `url/1` is `nil`, and lists are empty. The same applies once the connection
  itself has stopped.

  ## Type modules

  `use PlaywrightEx.ChannelOwner` defines the struct, an `Inspect`
  implementation, and a `JSON.Encoder` implementation that sends the handle
  as `{"guid": ...}` when it is passed as a param. Wire types without a
  module become a generic `%PlaywrightEx.ChannelOwner{}`.
  """

  alias PlaywrightEx.Connection

  @typedoc "Any object handle."
  @type t :: struct()

  @doc "Initial derived state, from the initializer."
  @callback init_state(initializer :: map()) :: map()

  @doc "Derived state after an event. Params are raw wire data (guids, not structs)."
  @callback handle_event(state :: map(), event :: String.t(), params :: map()) :: map()

  # Explicit and static: modules load lazily, so they cannot self-register.
  @types %{
    "Playwright" => PlaywrightEx.Playwright,
    "BrowserType" => PlaywrightEx.BrowserType,
    "Browser" => PlaywrightEx.Browser,
    "BrowserContext" => PlaywrightEx.BrowserContext,
    "Page" => PlaywrightEx.Page,
    "Frame" => PlaywrightEx.Frame,
    "Request" => PlaywrightEx.Request,
    "Response" => PlaywrightEx.Response
  }

  # Generic handle for types without a dedicated module.
  @derive {Inspect, only: [:type, :guid]}
  defstruct [:guid, :type, :connection, :table]

  defimpl JSON.Encoder do
    def encode(%{guid: guid}, encoder), do: encoder.(%{"guid" => guid}, encoder)
  end

  defmacro __using__(_opts) do
    quote do
      @behaviour PlaywrightEx.ChannelOwner

      @derive {Inspect, only: [:guid]}
      defstruct [:guid, :connection, :table]

      @type t :: %__MODULE__{guid: String.t(), connection: pid(), table: :ets.tid()}

      defimpl JSON.Encoder do
        def encode(%{guid: guid}, encoder), do: encoder.(%{"guid" => guid}, encoder)
      end

      @impl PlaywrightEx.ChannelOwner
      def init_state(_initializer), do: %{}

      @impl PlaywrightEx.ChannelOwner
      def handle_event(state, _event, _params), do: state

      defoverridable init_state: 1, handle_event: 3
    end
  end

  ## Registry callbacks, used by the connection

  @doc false
  def module_for(type), do: Map.get(@types, type)

  @doc false
  def init_state(type, initializer) do
    case module_for(type) do
      nil -> %{}
      module -> module.init_state(initializer)
    end
  end

  @doc false
  def handle_event(type, state, event, params) do
    case module_for(type) do
      nil -> state
      module -> module.handle_event(state, event, params)
    end
  end

  @doc false
  def wrap(type, guid, connection, table) do
    case module_for(type) do
      nil -> %__MODULE__{guid: guid, type: type, connection: connection, table: table}
      module -> struct(module, guid: guid, connection: connection, table: table)
    end
  end

  ## Helpers for type modules

  @doc """
  Returns the handle for `guid` on the same connection as `owner`, or `nil`
  if `guid` is `nil` or no longer known.
  """
  def ref(_owner, nil), do: nil
  def ref(owner, %{"guid" => guid}), do: ref(owner, guid)

  def ref(%{connection: connection, table: table}, guid) when is_binary(guid) do
    case element(table, guid, 2) do
      nil -> nil
      type -> wrap(type, guid, connection, table)
    end
  end

  @doc "Calls a protocol method on the object."
  def call(%{connection: connection, guid: guid}, method, params \\ %{}, opts \\ []) do
    Connection.send_message(connection, guid, method, params, opts)
  end

  @doc "Whether the object is still registered (not disposed)."
  def alive?(%{table: table, guid: guid}) do
    :ets.member(table, guid)
  rescue
    ArgumentError -> false
  end

  @doc "The object's initializer, or `nil` once disposed."
  def initializer(%{table: table, guid: guid}), do: element(table, guid, 5)

  @doc "The object's derived state, or `nil` once disposed."
  def state(%{table: table, guid: guid}), do: element(table, guid, 6)

  @doc "The parent object's handle, or `nil`."
  def parent(%{table: table, guid: guid} = owner), do: ref(owner, element(table, guid, 3))

  @doc "Live children of `owner` with the given wire type, in creation order."
  def children(%{table: table, guid: guid} = owner, type) do
    table
    |> :ets.match({:"$1", type, guid, :"$2", :_, :_})
    |> Enum.sort_by(fn [_guid, seq] -> seq end)
    |> Enum.map(fn [child, _seq] -> ref(owner, child) end)
  rescue
    ArgumentError -> []
  end

  # A single column, so reading never copies a whole row.
  defp element(table, guid, pos) do
    :ets.lookup_element(table, guid, pos, nil)
  rescue
    ArgumentError -> nil
  end
end
