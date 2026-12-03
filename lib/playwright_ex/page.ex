defmodule PlaywrightEx.Page do
  @moduledoc """
  A tab in a browser context.

  The frame list and closed flag are kept up to date from the page's
  `frameAttached`, `frameDetached` and `close` events. The server disposes a
  page right after closing it, so once `close/2` returns the page reports
  `closed?/1 == true` and `url/1 == nil`.
  """

  use PlaywrightEx.ChannelOwner

  alias PlaywrightEx.{ChannelOwner, Error, Frame, Options}

  @timeout 30_000

  @screenshot_options [
    :type,
    :quality,
    :full_page,
    :clip,
    :omit_background,
    :caret,
    :animations,
    :scale,
    :mask_color,
    :style
  ]

  @impl ChannelOwner
  def init_state(initializer) do
    %{
      frames: [initializer["mainFrame"]["guid"]],
      closed: initializer["isClosed"],
      viewport_size: initializer["viewportSize"]
    }
  end

  @impl ChannelOwner
  def handle_event(state, "close", _params), do: %{state | closed: true}

  def handle_event(state, "frameAttached", %{"frame" => %{"guid" => guid}}),
    do: %{state | frames: state.frames ++ [guid]}

  def handle_event(state, "frameDetached", %{"frame" => %{"guid" => guid}}),
    do: %{state | frames: List.delete(state.frames, guid)}

  def handle_event(state, "viewportSizeChanged", params),
    do: %{state | viewport_size: params["viewportSize"]}

  def handle_event(state, _event, _params), do: state

  @doc "The browser context the page belongs to."
  def context(page) do
    case ChannelOwner.parent(page) do
      %PlaywrightEx.BrowserContext{} = context -> context
      _ -> nil
    end
  end

  @doc "The main frame."
  def main_frame(page),
    do: ChannelOwner.ref(page, (ChannelOwner.initializer(page) || %{})["mainFrame"])

  @doc "All attached frames, main frame first."
  def frames(page) do
    case ChannelOwner.state(page) do
      %{frames: guids} -> guids |> Enum.map(&ChannelOwner.ref(page, &1)) |> Enum.reject(&is_nil/1)
      nil -> []
    end
  end

  @doc "Whether the page has been closed (or is gone)."
  def closed?(page), do: not match?(%{closed: false}, ChannelOwner.state(page))

  @doc "The viewport size as `%{\"width\" => w, \"height\" => h}`, or `nil`."
  def viewport_size(page), do: (ChannelOwner.state(page) || %{})[:viewport_size]

  @doc "The main frame's URL, or `nil` once the page is gone."
  def url(page) do
    case main_frame(page) do
      nil -> nil
      frame -> Frame.url(frame)
    end
  end

  @doc "Navigates the main frame. See `PlaywrightEx.Frame.goto/3`."
  def goto(page, url, opts \\ []), do: with_main_frame(page, &Frame.goto(&1, url, opts))

  @doc "The document title. See `PlaywrightEx.Frame.title/1`."
  def title(page), do: with_main_frame(page, &Frame.title/1)

  @doc """
  Takes a screenshot and returns the image bytes.

  ## Options

    * `:path` - also write the image to this file. The format is taken from
      its extension unless `:type` is given.
    * `:type` - `:png` (default), `:jpeg` or `:webp`.
    * `:full_page`, `:clip` (`%{x:, y:, width:, height:}`), `:quality`,
      `:omit_background`, `:caret`, `:animations`, `:scale`, `:mask_color`,
      `:style`
    * `:timeout` - milliseconds, defaults to 30_000. `0` disables it.
  """
  @spec screenshot(t(), keyword()) :: {:ok, binary()} | {:error, Error.t()}
  def screenshot(page, opts \\ []) do
    {timeout, opts} = Keyword.pop(opts, :timeout, @timeout)
    {path, opts} = Keyword.pop(opts, :path)
    opts = if path, do: Keyword.put_new(opts, :type, type_from_path(path)), else: opts

    with {:ok, %{"binary" => base64}} <-
           ChannelOwner.call(page, "screenshot", Options.to_params(opts, @screenshot_options),
             timeout: timeout
           ) do
      image = Base.decode64!(base64)

      if path do
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, image)
      end

      {:ok, image}
    end
  end

  @doc "Closes the page. Closing a closed page is a no-op."
  @spec close(t(), keyword()) :: :ok | {:error, Error.t()}
  def close(page, opts \\ []) do
    case ChannelOwner.call(page, "close", Options.to_params(opts, [:reason])) do
      {:ok, _} -> :ok
      {:error, %Error{name: "TargetClosedError"}} -> :ok
      error -> error
    end
  end

  defp with_main_frame(page, fun) do
    case main_frame(page) do
      nil -> {:error, %Error{name: "TargetClosedError", message: "Page has been closed"}}
      frame -> fun.(frame)
    end
  end

  defp type_from_path(path) do
    case path |> Path.extname() |> String.downcase() do
      ext when ext in [".jpg", ".jpeg"] -> :jpeg
      ".webp" -> :webp
      _ -> :png
    end
  end
end
