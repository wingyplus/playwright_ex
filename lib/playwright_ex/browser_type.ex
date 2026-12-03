defmodule PlaywrightEx.BrowserType do
  @moduledoc "A browser engine (`chromium`, `firefox` or `webkit`) that can launch browsers."

  use PlaywrightEx.ChannelOwner

  alias PlaywrightEx.{ChannelOwner, Options}

  @launch_timeout 180_000

  @launch_options [
    :channel,
    :executable_path,
    :args,
    :ignore_default_args,
    :ignore_all_default_args,
    :env,
    :headless,
    :proxy,
    :downloads_path,
    :traces_dir,
    :chromium_sandbox,
    :firefox_user_prefs,
    :slow_mo,
    handle_sigint: "handleSIGINT",
    handle_sigterm: "handleSIGTERM",
    handle_sighup: "handleSIGHUP"
  ]

  @doc "The engine name: `\"chromium\"`, `\"firefox\"` or `\"webkit\"`."
  def name(browser_type), do: init(browser_type, "name")

  @doc "Path of the bundled browser executable for this engine."
  def executable_path(browser_type), do: init(browser_type, "executablePath")

  @doc """
  Launches a browser.

  ## Options

    * `:headless` - defaults to `true`.
    * `:channel` - e.g. `"chrome"` or `"msedge"` to use an installed browser.
    * `:executable_path`, `:args`, `:proxy`, `:downloads_path`, `:traces_dir`,
      `:chromium_sandbox`, `:firefox_user_prefs`, `:slow_mo`,
      `:handle_sigint`, `:handle_sigterm`, `:handle_sighup`
    * `:ignore_default_args` - `true` to drop all default args, or a list of
      args to drop.
    * `:env` - a map of environment variables for the browser.
    * `:timeout` - milliseconds, defaults to 180_000. `0` disables it.
  """
  @spec launch(t(), keyword()) ::
          {:ok, PlaywrightEx.Browser.t()} | {:error, PlaywrightEx.Error.t()}
  def launch(browser_type, opts \\ []) do
    {timeout, opts} = Keyword.pop(opts, :timeout, @launch_timeout)

    opts =
      opts
      |> Keyword.put_new(:headless, true)
      |> normalize_ignore_default_args()
      |> Keyword.update(:env, nil, &env_to_array/1)

    params = Options.to_params(opts, @launch_options)

    with {:ok, %{"browser" => browser}} <-
           ChannelOwner.call(browser_type, "launch", params, timeout: timeout) do
      {:ok, browser}
    end
  end

  defp normalize_ignore_default_args(opts) do
    case Keyword.pop(opts, :ignore_default_args) do
      {true, opts} -> Keyword.put(opts, :ignore_all_default_args, true)
      {args, opts} when is_list(args) -> Keyword.put(opts, :ignore_default_args, args)
      {_, opts} -> opts
    end
  end

  defp env_to_array(nil), do: nil

  defp env_to_array(env),
    do: Enum.map(env, fn {k, v} -> %{"name" => to_string(k), "value" => to_string(v)} end)

  defp init(owner, key), do: (ChannelOwner.initializer(owner) || %{})[key]
end
