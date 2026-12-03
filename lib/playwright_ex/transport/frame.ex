defmodule PlaywrightEx.Transport.Frame do
  @moduledoc """
  Length-prefixed framing used by the Playwright driver's pipe transport.

  Every message is a 4-byte **little-endian** unsigned length followed by
  that many bytes of UTF-8 JSON. Note that Erlang's `{:packet, 4}` port
  option uses big-endian, so framing has to be done by hand.

  Decoding is incremental: a frame split across many chunks (a large
  screenshot arrives as one frame in many pipe reads) is collected as a list
  of chunks and joined once, when it is complete, so each byte is copied a
  bounded number of times.
  """

  # Full-page screenshots are base64 inside a single frame, so this has to be
  # generous; it exists to catch a corrupt length, not to limit normal use.
  @default_max_frame_size 512 * 1024 * 1024

  defstruct header: <<>>, need: nil, size: 0, chunks: [], max: @default_max_frame_size

  @typedoc "Decoder state; create one with `new/1`."
  @opaque t :: %__MODULE__{}

  @doc """
  Frames a payload. Returns iodata ready to be written to the driver.
  """
  @spec encode(iodata()) :: iodata()
  def encode(payload) do
    [<<IO.iodata_length(payload)::little-unsigned-32>>, payload]
  end

  @doc """
  Creates a decoder.

  ## Options

    * `:max_frame_size` - the largest frame accepted, in bytes. A larger
      announced length is an error. Defaults to 512 MiB.
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    %__MODULE__{max: Keyword.get(opts, :max_frame_size, @default_max_frame_size)}
  end

  @doc """
  Feeds `chunk` to the decoder and extracts every complete frame.

  Returns `{:ok, payloads, decoder}` with payloads in arrival order, or
  `{:error, {:frame_too_large, size, max}}`.
  """
  @spec decode(t(), binary()) :: {:ok, [binary()], t()} | {:error, term()}
  def decode(%__MODULE__{} = decoder, chunk) do
    do_decode(decoder, chunk, [])
  end

  # Waiting for (the rest of) a header. The header buffer is < 4 bytes, so
  # appending to it is cheap.
  defp do_decode(%{need: nil, header: header} = d, chunk, acc) do
    case header <> chunk do
      <<len::little-unsigned-32, _::binary>> when len > d.max ->
        {:error, {:frame_too_large, len, d.max}}

      # Fast path: the whole payload is already here.
      <<len::little-unsigned-32, payload::binary-size(len), rest::binary>> ->
        do_decode(%{d | header: <<>>}, rest, [payload | acc])

      <<len::little-unsigned-32, rest::binary>> ->
        d = %{d | header: <<>>, need: len, size: byte_size(rest), chunks: [rest]}
        {:ok, Enum.reverse(acc), d}

      partial ->
        {:ok, Enum.reverse(acc), %{d | header: partial}}
    end
  end

  # Collecting a payload.
  defp do_decode(%{need: need, size: size} = d, chunk, acc) do
    missing = need - size

    case chunk do
      <<last::binary-size(^missing), rest::binary>> ->
        payload = IO.iodata_to_binary(Enum.reverse(d.chunks, [last]))
        do_decode(%{d | need: nil, size: 0, chunks: []}, rest, [payload | acc])

      _ ->
        d = %{d | size: size + byte_size(chunk), chunks: [chunk | d.chunks]}
        {:ok, Enum.reverse(acc), d}
    end
  end
end
