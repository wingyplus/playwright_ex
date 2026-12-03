defmodule PlaywrightEx.Frame do
  @moduledoc """
  A frame in a page. Every page has a main frame; iframes are child frames.

  `url/1`, `name/1` and the load states are kept up to date from the
  frame's `navigated` and `loadstate` events.
  """

  use PlaywrightEx.ChannelOwner

  alias PlaywrightEx.{ChannelOwner, Error, Options}

  @navigation_timeout 30_000

  @impl ChannelOwner
  def init_state(initializer) do
    %{
      url: initializer["url"],
      name: initializer["name"],
      load_states: initializer["loadStates"] || []
    }
  end

  @impl ChannelOwner
  def handle_event(state, "navigated", %{"url" => url, "name" => name}),
    do: %{state | url: url, name: name}

  def handle_event(state, "loadstate", params) do
    load_states =
      state.load_states
      |> then(&if(add = params["add"], do: Enum.uniq(&1 ++ [add]), else: &1))
      |> then(&if(remove = params["remove"], do: List.delete(&1, remove), else: &1))

    %{state | load_states: load_states}
  end

  def handle_event(state, _event, _params), do: state

  @doc "The frame's current URL, or `nil` once it is gone."
  def url(frame), do: field(frame, :url)

  @doc "The frame's name attribute, or `nil` once it is gone."
  def name(frame), do: field(frame, :name)

  @doc "Lifecycle events reached by the current document, e.g. `[\"commit\", \"load\"]`."
  def load_states(frame), do: field(frame, :load_states) || []

  @doc "The page this frame belongs to."
  def page(frame) do
    case ChannelOwner.parent(frame) do
      %PlaywrightEx.Page{} = page -> page
      _ -> nil
    end
  end

  @doc "The parent frame, or `nil` for the main frame."
  def parent_frame(frame),
    do: ChannelOwner.ref(frame, (ChannelOwner.initializer(frame) || %{})["parentFrame"])

  @doc "Attached child frames, in attach order."
  def child_frames(frame) do
    case page(frame) do
      nil -> []
      page -> Enum.filter(PlaywrightEx.Page.frames(page), &(parent_frame(&1) == frame))
    end
  end

  @doc "Whether the frame has been detached from its page."
  def detached?(frame) do
    case page(frame) do
      nil -> true
      page -> frame not in PlaywrightEx.Page.frames(page)
    end
  end

  @doc """
  Navigates the frame to `url` and returns the main resource response
  (`nil` for e.g. `about:blank`, `data:` URLs or same-document navigations).

  ## Options

    * `:wait_until` - `:load` (default), `:domcontentloaded`, `:networkidle`
      or `:commit`.
    * `:referer` - the Referer header value.
    * `:timeout` - milliseconds, defaults to 30_000. `0` disables it.
  """
  @spec goto(t(), String.t(), keyword()) ::
          {:ok, PlaywrightEx.Response.t() | nil} | {:error, Error.t()}
  def goto(frame, url, opts \\ []) do
    {timeout, opts} = Keyword.pop(opts, :timeout, @navigation_timeout)
    opts = Keyword.put_new(opts, :wait_until, :load)
    params = Map.put(Options.to_params(opts, [:wait_until, :referer]), "url", url)

    with {:ok, result} <- ChannelOwner.call(frame, "goto", params, timeout: timeout) do
      {:ok, result["response"]}
    end
  end

  @doc "The document title."
  @spec title(t()) :: {:ok, String.t()} | {:error, Error.t()}
  def title(frame) do
    with {:ok, %{"value" => title}} <- ChannelOwner.call(frame, "title"), do: {:ok, title}
  end

  defp field(frame, key) do
    case ChannelOwner.state(frame) do
      %{^key => value} -> value
      nil -> nil
    end
  end
end
