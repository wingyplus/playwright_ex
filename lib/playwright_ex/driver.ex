defmodule PlaywrightEx.Driver do
  @version "1.65.1"

  @moduledoc """
  Locates (and installs) the Playwright driver: a Node.js binary plus the
  `playwright-core` package, whose `cli.js run-driver` is the server this SDK
  talks to.

  Install it with `mix playwright.install`, which puts both into
  `install_dir/0` (by default `_build/playwright-#{@version}`):

      _build/playwright-1.65.1/
        bin/node            # node.exe on Windows
        package/cli.js      # playwright-core

  ## Resolution

  The driver directory (the one containing `cli.js`) is, in order:

    1. the `:driver_path` option
    2. `config :playwright_ex, driver_path: "..."`
    3. the `PLAYWRIGHT_DRIVER_PATH` environment variable
    4. `package/` in `install_dir/0`

  The `node` executable is, in order: the `:node_path` option,
  `config :playwright_ex, node_path: "..."`, `PLAYWRIGHT_NODE_PATH`, the
  installed `bin/node` in `install_dir/0`, then `node` on `PATH`.

  `install_dir/0` can be changed with `config :playwright_ex, install_dir: "..."`.

  The SDK targets exactly one `playwright-core` version (`version/0`): the
  protocol is not stable across Playwright releases.
  """

  @core_integrity "sha512-hqPpz7blSMPxWVdoeE1yiBSzXsKiVOd2k+kjCvmUywD2GPO2Dd9HfcWnq9NN0GHbNZDFgZ9JfBFr+X5/BLo0qw=="
  @core_url "https://registry.npmjs.org/playwright-core/-/playwright-core-#{@version}.tgz"

  # Node.js LTS, from https://nodejs.org/dist/v26.14.0/SHASUMS256.txt.
  # playwright-core 1.65 needs Node >= 20.
  @node_version "26.14.0"
  @node_sha256 %{
    "darwin-arm64.tar.gz" => "1c65aaa7d4f1a86e3448f09c536ea45f6e23e2ef472390eee080e9a8deb9a1fe",
    "darwin-x64.tar.gz" => "beb83702da2b17cef03a9b714ece776ccdc4cc424c21d6403e4f5d12d9a74ce8",
    "linux-arm64.tar.gz" => "206121672327663b8b41d73a3a72bd412f4e5d336aad55cbdb3abe4af06787c7",
    "linux-x64.tar.gz" => "a7fa9204c3f21869de0e3e6658ad8fbd119ade99de373d5791c3b72a7f34341c",
    "win-arm64.zip" => "0ac064b041fe012ca8f95ee97f021f1d9538bb01b891d069a26a1874d1a17c20",
    "win-x64.zip" => "3a86e25cddbf8d669289f91130c59ba6b0d4a0f4726a5a1d85f26ea50806920c"
  }

  @doc "The `playwright-core` version this SDK is written against."
  def version, do: @version

  @doc "The Node.js version `install/1` downloads."
  def node_version, do: @node_version

  @doc "Where `mix playwright.install` puts the driver."
  def install_dir do
    Application.get_env(:playwright_ex, :install_dir) ||
      Path.expand("_build/playwright-#{@version}")
  end

  @doc """
  Whether `playwright-core` is installed in `install_dir/0`. (The bundled
  Node.js may be missing on platforms without an official Node build; `node`
  is then taken from `PLAYWRIGHT_NODE_PATH` or `PATH`.)
  """
  def installed?, do: installed?(install_dir())

  defp installed?(dir), do: File.regular?(Path.join([dir, "package", "cli.js"]))

  @doc false
  def cli_path(opts) do
    dir =
      opts[:driver_path] ||
        Application.get_env(:playwright_ex, :driver_path) ||
        System.get_env("PLAYWRIGHT_DRIVER_PATH")

    cli = if dir, do: Path.join(Path.expand(dir), "cli.js"), else: installed_cli()

    cond do
      File.regular?(cli) -> {:ok, cli}
      dir -> {:error, {:driver_not_found, cli}}
      true -> {:error, {:driver_not_installed, "run `mix playwright.install` (looked in #{cli})"}}
    end
  end

  @doc false
  def node_path(opts) do
    configured =
      opts[:node_path] ||
        Application.get_env(:playwright_ex, :node_path) ||
        System.get_env("PLAYWRIGHT_NODE_PATH")

    cond do
      configured -> {:ok, Path.expand(configured)}
      File.regular?(installed_node()) -> {:ok, installed_node()}
      path = System.find_executable("node") -> {:ok, path}
      true -> {:error, :node_not_found}
    end
  end

  defp installed_cli, do: Path.join([install_dir(), "package", "cli.js"])
  defp installed_node, do: Path.join([install_dir(), "bin", node_exe()])

  defp node_exe, do: if(match?({:win32, _}, :os.type()), do: "node.exe", else: "node")

  ## Installation

  @doc """
  Downloads Node.js and `playwright-core` into `install_dir/0`.

  Both downloads are checked against checksums pinned in this module. The
  install is built in a temporary directory and moved into place, so an
  interrupted install never leaves a half-populated `install_dir/0`.

  On a platform without an official Node.js build (e.g. Alpine/musl or
  riscv64), only `playwright-core` is installed and `{:ok, dir, :no_node}`
  is returned; provide Node.js >= 20 via `PLAYWRIGHT_NODE_PATH` or `PATH`.

  ## Options

    * `:force` - reinstall even if already installed.
    * `:dir` - install somewhere else than `install_dir/0`.
    * `:fetch` - `fn url -> {:ok, binary} | {:error, reason} end`, for tests.
    * `:platform` - `{:os.type(), arch}` with arch `"x64"` or `"arm64"`,
      instead of the host's, for tests.
    * `:node_sha256`, `:core_integrity` - checksum overrides, for tests.
  """
  @spec install(keyword()) :: {:ok, Path.t()} | {:ok, Path.t(), :no_node} | {:error, term()}
  def install(opts \\ []) do
    dir = Keyword.get(opts, :dir, install_dir())

    if installed?(dir) and not Keyword.get(opts, :force, false) do
      {:ok, dir}
    else
      fetch = Keyword.get(opts, :fetch, &http_get/1)
      tmp = "#{dir}.tmp-#{System.unique_integer([:positive])}"

      try do
        node =
          case node_target(opts) do
            {:ok, target} -> install_node(tmp, target, fetch, opts)
            {:error, {:unsupported_platform, _, _, _}} -> :no_node
          end

        with ok when ok in [:ok, :no_node] <- node,
             :ok <- install_core(tmp, fetch, opts) do
          File.rm_rf!(dir)
          File.mkdir_p!(Path.dirname(dir))
          File.rename!(tmp, dir)
          if node == :no_node, do: {:ok, dir, :no_node}, else: {:ok, dir}
        end
      after
        File.rm_rf(tmp)
      end
    end
  end

  @doc false
  # "<os>-<arch>.<ext>" as used in Node's release file names.
  def node_target(opts \\ []) do
    {os, arch} = Keyword.get_lazy(opts, :platform, fn -> {:os.type(), arch()} end)
    node_target(os, arch)
  end

  @doc false
  def node_target({:unix, :darwin}, arch) when arch in ["arm64", "x64"],
    do: {:ok, "darwin-#{arch}.tar.gz"}

  def node_target({:unix, :linux}, arch) when arch in ["arm64", "x64"],
    do: {:ok, "linux-#{arch}.tar.gz"}

  def node_target({:win32, _}, arch) when arch in ["arm64", "x64"], do: {:ok, "win-#{arch}.zip"}

  def node_target(os, arch) do
    {:error,
     {:unsupported_platform, os, arch,
      "no official Node.js build; provide Node.js >= 20 via PLAYWRIGHT_NODE_PATH or PATH"}}
  end

  defp arch do
    case :os.type() do
      {:win32, _} -> System.get_env("PROCESSOR_ARCHITECTURE", "")
      _ -> List.to_string(:erlang.system_info(:system_architecture))
    end
    |> normalize_arch()
  end

  @doc false
  # Maps a system architecture string (e.g. "aarch64-apple-darwin24.0.0",
  # "x86_64-pc-linux-musl", "AMD64") to Node's arch name. Official Node
  # builds link against glibc, so musl systems keep a distinct name that
  # node_target/2 does not accept.
  def normalize_arch(arch) do
    arch = String.downcase(arch)

    if String.contains?(arch, "musl") do
      arch
    else
      do_normalize_arch(arch)
    end
  end

  defp do_normalize_arch(arch) do
    case arch do
      "aarch64" <> _ -> "arm64"
      "arm64" <> _ -> "arm64"
      "x86_64" <> _ -> "x64"
      "amd64" <> _ -> "x64"
      other -> other
    end
  end

  defp install_node(tmp, target, fetch, opts) do
    expected = Keyword.get(opts, :node_sha256, @node_sha256[target])
    platform = target |> String.replace_suffix(".tar.gz", "") |> String.replace_suffix(".zip", "")
    base = "node-v#{@node_version}-#{platform}"
    url = "https://nodejs.org/dist/v#{@node_version}/node-v#{@node_version}-#{target}"

    with {:ok, archive} <- fetch.(url),
         :ok <- verify(archive, :sha256, expected, url) do
      extract_dir = Path.join(tmp, "node-extract")
      File.mkdir_p!(extract_dir)
      bin_dir = Path.join(tmp, "bin")
      File.mkdir_p!(bin_dir)

      {member, exe} =
        if String.ends_with?(target, ".zip"),
          do: {"#{base}/node.exe", "node.exe"},
          else: {"#{base}/bin/node", "node"}

      with :ok <- extract(target, archive, extract_dir, [member]) do
        dest = Path.join(bin_dir, exe)
        File.rename!(Path.join(extract_dir, member), dest)
        File.chmod!(dest, 0o755)
        File.rm_rf!(extract_dir)
        :ok
      end
    end
  end

  defp install_core(tmp, fetch, opts) do
    expected = Keyword.get(opts, :core_integrity, @core_integrity)

    with {:ok, tarball} <- fetch.(@core_url),
         :ok <- verify(tarball, :sha512, expected, @core_url),
         :ok <- extract(".tar.gz", tarball, tmp, :all) do
      if File.regular?(Path.join([tmp, "package", "cli.js"])),
        do: :ok,
        else: {:error, {:bad_archive, @core_url, "no package/cli.js"}}
    end
  end

  defp verify(data, :sha256, expected, url) when is_binary(expected) do
    actual = :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
    if actual == String.downcase(expected), do: :ok, else: {:error, {:checksum_mismatch, url}}
  end

  # npm's Subresource Integrity format: "sha512-<base64>".
  defp verify(data, :sha512, "sha512-" <> expected, url) do
    if Base.encode64(:crypto.hash(:sha512, data)) == expected,
      do: :ok,
      else: {:error, {:checksum_mismatch, url}}
  end

  defp verify(_data, _algo, nil, url), do: {:error, {:no_pinned_checksum, url}}

  defp extract(name, archive, cwd, files) do
    result =
      if String.ends_with?(name, ".zip") do
        opts = [cwd: String.to_charlist(cwd)]

        opts =
          if files == :all,
            do: opts,
            else: [{:file_list, Enum.map(files, &String.to_charlist/1)} | opts]

        :zip.extract(archive, opts)
      else
        opts = [:compressed, cwd: String.to_charlist(cwd)]

        opts =
          if files == :all,
            do: opts,
            else: [{:files, Enum.map(files, &String.to_charlist/1)} | opts]

        :erl_tar.extract({:binary, archive}, opts)
      end

    case result do
      :ok -> :ok
      {:ok, _} -> :ok
      {:error, reason} -> {:error, {:extract_failed, name, reason}}
    end
  end

  defp http_get(url) do
    {:ok, _} = Application.ensure_all_started([:inets, :ssl])
    configure_proxy()

    http_options = [
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        depth: 3,
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]

    case :httpc.request(:get, {String.to_charlist(url), []}, http_options, body_format: :binary) do
      {:ok, {{_, 200, _}, _headers, body}} -> {:ok, body}
      {:ok, {{_, status, _}, _headers, _body}} -> {:error, {:http_status, status, url}}
      {:error, reason} -> {:error, {:http_error, reason, url}}
    end
  end

  defp configure_proxy do
    for {scheme, vars} <- [
          proxy: ~w(HTTP_PROXY http_proxy),
          https_proxy: ~w(HTTPS_PROXY https_proxy)
        ],
        proxy = Enum.find_value(vars, &System.get_env/1),
        %URI{host: host, port: port} when is_binary(host) <- [URI.parse(proxy)] do
      :httpc.set_options([{scheme, {{String.to_charlist(host), port}, []}}])
    end

    :ok
  end
end
