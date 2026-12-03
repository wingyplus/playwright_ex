defmodule PlaywrightEx.DriverTest do
  use ExUnit.Case, async: true

  alias PlaywrightEx.Driver

  @moduletag :tmp_dir

  @linux {{:unix, :linux}, "x64"}
  @windows {{:win32, :nt}, "x64"}

  defp tgz(entries) do
    entries = for {name, data} <- entries, do: {String.to_charlist(name), data}
    path = Path.join(System.tmp_dir!(), "pw_ex_#{System.unique_integer([:positive])}.tgz")
    :ok = :erl_tar.create(String.to_charlist(path), entries, [:compressed])
    data = File.read!(path)
    File.rm!(path)
    data
  end

  defp sha256(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  # A fake Node archive (tar.gz, or zip for Windows) and playwright-core
  # tarball, with matching checksum overrides.
  defp fixtures(platform \\ @linux) do
    member = "node-v#{Driver.node_version()}"

    node =
      case platform do
        @windows ->
          {:ok, {_, zip}} =
            :zip.create(~c"n.zip", [{~c"#{member}-win-x64/node.exe", "MZ"}], [:memory])

          zip

        _ ->
          tgz([{"#{member}-linux-x64/bin/node", "#!/bin/sh\necho fake\n"}])
      end

    core = tgz([{"package/cli.js", "// cli"}, {"package/package.json", "{}"}])

    %{
      node: node,
      core: core,
      opts: [
        platform: platform,
        node_sha256: sha256(node),
        core_integrity: "sha512-" <> Base.encode64(:crypto.hash(:sha512, core))
      ]
    }
  end

  defp fetch(%{node: node, core: core}) do
    test = self()

    fn url ->
      send(test, {:fetched, url})
      if String.contains?(url, "nodejs.org"), do: {:ok, node}, else: {:ok, core}
    end
  end

  defp install(f, dir, extra \\ []),
    do: Driver.install([dir: dir, fetch: fetch(f)] ++ Keyword.merge(f.opts, extra))

  test "installs node and playwright-core into the directory", %{tmp_dir: tmp} do
    f = fixtures()
    dir = Path.join(tmp, "playwright")

    assert {:ok, ^dir} = install(f, dir)

    assert_received {:fetched, url}

    assert url ==
             "https://nodejs.org/dist/v#{Driver.node_version()}/node-v#{Driver.node_version()}-linux-x64.tar.gz"

    assert_received {:fetched,
                     "https://registry.npmjs.org/playwright-core/-/playwright-core-1.65.1.tgz"}

    assert File.read!(Path.join([dir, "package", "cli.js"])) == "// cli"
    node = Path.join([dir, "bin", "node"])
    assert Bitwise.band(File.stat!(node).mode, 0o111) != 0
    assert {"fake\n", 0} = System.cmd(node, [])

    # Nothing left over next to the install.
    assert File.ls!(tmp) == ["playwright"]
  end

  test "installs from the Windows zip layout", %{tmp_dir: tmp} do
    f = fixtures(@windows)
    dir = Path.join(tmp, "playwright")

    assert {:ok, ^dir} = install(f, dir)
    assert_received {:fetched, "https://nodejs.org/dist/" <> url}
    assert String.ends_with?(url, "-win-x64.zip")
    assert File.read!(Path.join([dir, "bin", "node.exe"])) == "MZ"
  end

  test "unsupported platforms still get playwright-core", %{tmp_dir: tmp} do
    f = fixtures()
    dir = Path.join(tmp, "playwright")

    assert {:ok, ^dir, :no_node} = install(f, dir, platform: {{:unix, :linux}, "riscv64"})
    refute_received {:fetched, "https://nodejs.org" <> _}
    assert File.regular?(Path.join([dir, "package", "cli.js"]))
    refute File.exists?(Path.join(dir, "bin"))
  end

  test "a complete install is kept unless forced", %{tmp_dir: tmp} do
    f = fixtures()
    dir = Path.join(tmp, "playwright")
    File.mkdir_p!(Path.join(dir, "package"))
    File.write!(Path.join([dir, "package", "cli.js"]), "// old")

    assert {:ok, ^dir} = install(f, dir)
    refute_received {:fetched, _}
    assert File.read!(Path.join([dir, "package", "cli.js"])) == "// old"

    assert {:ok, ^dir} = install(f, dir, force: true)
    assert File.read!(Path.join([dir, "package", "cli.js"])) == "// cli"
  end

  test "an incomplete directory is replaced", %{tmp_dir: tmp} do
    f = fixtures()
    dir = Path.join(tmp, "playwright")
    File.mkdir_p!(Path.join(dir, "junk"))

    assert {:ok, ^dir} = install(f, dir)
    assert File.ls!(dir) |> Enum.sort() == ["bin", "package"]
  end

  test "a checksum mismatch aborts and leaves nothing behind", %{tmp_dir: tmp} do
    f = fixtures()
    bad = "sha512-" <> Base.encode64(:crypto.hash(:sha512, "other"))

    assert {:error, {:checksum_mismatch, "https://registry.npmjs.org/" <> _}} =
             install(f, Path.join(tmp, "playwright"), core_integrity: bad)

    assert File.ls!(tmp) == []
  end

  test "download errors are returned", %{tmp_dir: tmp} do
    f = fixtures()
    opts = [dir: Path.join(tmp, "p"), fetch: fn _ -> {:error, :nope} end] ++ f.opts
    assert {:error, :nope} = Driver.install(opts)
  end

  test "normalizes architecture strings and keeps musl unsupported" do
    assert Driver.normalize_arch("aarch64-apple-darwin24.0.0") == "arm64"
    assert Driver.normalize_arch("x86_64-pc-linux-gnu") == "x64"
    assert Driver.normalize_arch("aarch64-unknown-linux-gnu") == "arm64"
    assert Driver.normalize_arch("AMD64") == "x64"
    assert Driver.normalize_arch("ARM64") == "arm64"

    for musl <- ["x86_64-pc-linux-musl", "aarch64-alpine-linux-musl"] do
      arch = Driver.normalize_arch(musl)

      assert {:error, {:unsupported_platform, _, ^arch, _}} =
               Driver.node_target({:unix, :linux}, arch)
    end
  end

  test "every supported platform has a pinned node checksum" do
    for os <- [{:unix, :darwin}, {:unix, :linux}, {:win32, :nt}], arch <- ["arm64", "x64"] do
      assert {:ok, _target} = Driver.node_target(os, arch)

      # The real pinned checksum is used, so a wrong body must be rejected
      # (rather than failing with :no_pinned_checksum).
      assert {:error, {:checksum_mismatch, "https://nodejs.org/" <> _}} =
               Driver.install(
                 dir: "/nonexistent",
                 fetch: fn _ -> {:ok, "x"} end,
                 platform: {os, arch}
               )
    end
  end
end
