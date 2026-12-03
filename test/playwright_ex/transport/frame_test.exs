defmodule PlaywrightEx.Transport.FrameTest do
  use ExUnit.Case, async: true

  alias PlaywrightEx.Transport.Frame

  defp frame(payload), do: IO.iodata_to_binary(Frame.encode(payload))

  # Feeds chunks one by one, collecting every payload.
  defp feed(chunks, decoder \\ Frame.new()) do
    Enum.reduce(chunks, {[], decoder}, fn chunk, {acc, d} ->
      {:ok, payloads, d} = Frame.decode(d, chunk)
      {acc ++ payloads, d}
    end)
  end

  test "encodes with a little-endian byte length" do
    assert frame("héllo") == <<6, 0, 0, 0>> <> "héllo"
  end

  test "decodes several frames in one chunk" do
    assert {:ok, ["a", "bc", ""], _} =
             Frame.decode(Frame.new(), frame("a") <> frame("bc") <> frame(""))
  end

  test "keeps a partial header" do
    <<head::binary-size(2), tail::binary>> = frame("abc")
    assert {["abc"], _} = feed([head, tail])
  end

  test "keeps a partial payload" do
    <<head::binary-size(6), tail::binary>> = frame("abcdef")
    assert {["abcdef", "x"], _} = feed([head, tail <> frame("x")])
  end

  test "round-trips every possible split point" do
    data = frame(~s({"id":1})) <> frame(~s({"id":2}))

    for i <- 0..byte_size(data) do
      <<a::binary-size(^i), b::binary>> = data
      assert {[~s({"id":1}), ~s({"id":2})], _} = feed([a, b])
    end
  end

  test "reassembles a multi-megabyte frame split into many small chunks" do
    payload = :crypto.strong_rand_bytes(8 * 1024 * 1024)
    data = frame(payload) <> frame("next")
    chunks = for <<chunk::binary-size(4096) <- data>>, do: chunk
    rest = binary_part(data, length(chunks) * 4096, rem(byte_size(data), 4096))

    {time, {payloads, _}} = :timer.tc(fn -> feed(chunks ++ [rest]) end)

    assert payloads == [payload, "next"]
    # Quadratic re-copying of an 8 MiB buffer over ~2000 chunks takes many
    # seconds; linear collection takes milliseconds.
    assert time < 2_000_000
  end

  test "rejects a frame larger than :max_frame_size" do
    decoder = Frame.new(max_frame_size: 10)
    assert {:ok, ["0123456789"], decoder} = Frame.decode(decoder, frame("0123456789"))
    assert {:error, {:frame_too_large, 11, 10}} = Frame.decode(decoder, <<11, 0, 0, 0>>)
  end
end
