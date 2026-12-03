# Integration tests need the driver: `mix playwright.install --no-browsers`,
# or PLAYWRIGHT_DRIVER_PATH pointing at a playwright-core package directory.
#
# Browser tests additionally need PLAYWRIGHT_BROWSER_TESTS=1 and a browser:
# either a Playwright-installed one (`mix playwright.install chromium`) or an
# installed one picked with PLAYWRIGHT_CHANNEL (e.g. "chrome").
exclude =
  cond do
    match?({:error, _}, PlaywrightEx.Driver.cli_path([])) -> [:integration, :browser]
    is_nil(System.get_env("PLAYWRIGHT_BROWSER_TESTS")) -> [:browser]
    true -> []
  end

ExUnit.start(exclude: exclude)
