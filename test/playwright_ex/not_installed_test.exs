defmodule PlaywrightEx.NotInstalledTest do
  # Changes application env, so not async.
  use ExUnit.Case, async: false

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp} do
    previous = Application.get_env(:playwright_ex, :install_dir)
    Application.put_env(:playwright_ex, :install_dir, tmp)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:playwright_ex, :install_dir, previous),
        else: Application.delete_env(:playwright_ex, :install_dir)
    end)
  end

  test "start/1 without an installed driver points at the mix task" do
    if System.get_env("PLAYWRIGHT_DRIVER_PATH"), do: System.delete_env("PLAYWRIGHT_DRIVER_PATH")

    refute PlaywrightEx.Driver.installed?()
    assert {:error, {:driver_not_installed, hint}} = PlaywrightEx.start()
    assert hint =~ "mix playwright.install"
  end
end
