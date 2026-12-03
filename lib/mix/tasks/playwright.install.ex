defmodule Mix.Tasks.Playwright.Install do
  @shortdoc "Installs the Playwright driver and browsers"

  @moduledoc """
  Installs the Playwright driver (Node.js + `playwright-core`) and browsers.

      $ mix playwright.install                   # driver + default browsers
      $ mix playwright.install chromium          # driver + Chromium only
      $ mix playwright.install --no-browsers     # driver only
      $ mix playwright.install --force           # reinstall the driver

  The driver goes into `PlaywrightEx.Driver.install_dir/0`
  (`_build/playwright-<version>` by default). Downloads are checked against
  checksums pinned in `PlaywrightEx.Driver`.

  Browsers are installed by the driver's own `cli.js install` into
  Playwright's shared browser cache (e.g. `~/Library/Caches/ms-playwright`,
  `~/.cache/ms-playwright`; see `PLAYWRIGHT_BROWSERS_PATH`). Every argument
  other than `--force` and `--no-browsers` is passed through to it, for
  example:

      $ mix playwright.install --with-deps chromium   # also install Linux system deps
      $ mix playwright.install --dry-run              # show what would be installed
  """

  use Mix.Task

  alias PlaywrightEx.Driver

  @impl true
  def run(args) do
    Mix.Task.run("app.config")

    {force, args} = take_flag(args, "--force")
    {no_browsers, args} = take_flag(args, "--no-browsers")

    install_driver(force)

    if no_browsers do
      Mix.shell().info("Skipping browsers (--no-browsers)")
    else
      install_browsers(args)
    end
  end

  defp install_driver(force) do
    dir = Driver.install_dir()

    if Driver.installed?() and not force do
      Mix.shell().info("Playwright driver #{Driver.version()} already installed in #{dir}")
    else
      Mix.shell().info(
        "Installing Playwright driver #{Driver.version()} (Node.js #{Driver.node_version()}) into #{dir}"
      )

      case Driver.install(force: true) do
        {:ok, _dir} ->
          Mix.shell().info("Playwright driver installed")

        {:ok, _dir, :no_node} ->
          Mix.shell().info([
            :yellow,
            "Playwright driver installed without Node.js: there is no official Node.js build " <>
              "for this platform. Provide Node.js >= 20 via PLAYWRIGHT_NODE_PATH or PATH."
          ])

        {:error, reason} ->
          Mix.raise("Could not install the Playwright driver: #{inspect(reason)}")
      end
    end
  end

  defp install_browsers(args) do
    {:ok, cli} = Driver.cli_path([])

    node =
      case Driver.node_path([]) do
        {:ok, node} ->
          node

        {:error, _} ->
          Mix.raise("Node.js not found: set PLAYWRIGHT_NODE_PATH or put node on PATH")
      end

    Mix.shell().info("Installing browsers: node cli.js install #{Enum.join(args, " ")}")

    case System.cmd(node, [cli, "install" | args], into: IO.stream(), stderr_to_stdout: true) do
      {_, 0} -> :ok
      {_, status} -> Mix.raise("Browser installation failed (exit status #{status})")
    end
  end

  defp take_flag(args, flag), do: {flag in args, List.delete(args, flag)}
end
