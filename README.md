# kino-av1

Pure-Crystal AV1 OBU bitstream, Sequence Header, Frame Header, `av1C`, IVF (`DKIF`/`AV01`) parser, and Main profile (8-bit 4:2:0) software video decoder, with optional hardware-accelerated decoding via [`kino-hw`](https://github.com/kino-player/kino-hw).

## Features

- **OBU Parser** (`Kino::AV1::OBU`): LEB128 decoding/encoding, OBU header and extension header parsing, temporal unit splitting, and keyframe detection.
- **Sequence Header Parser** (`Kino::AV1::SequenceHeader`): Full AV1 spec `OBU_SEQUENCE_HEADER` parsing including profile, level, tier, operating points, timing/decoder model info, max frame dimensions, superblock/tool flags, color configuration (8/10/12-bit, monochrome, primaries/transfer/matrix, subsampling, chroma sample position), and film grain presence.
- **Frame Header Parser** (`Kino::AV1::FrameHeader`): Fast parsing of `OBU_FRAME` / `OBU_FRAME_HEADER` frame type (`KeyFrame`, `InterFrame`, `IntraOnlyFrame`, `SwitchFrame`), `show_existing_frame`, and `show_frame`.
- **`av1C` Codec Configuration** (`Kino::AV1::AV1C`): Parse and serialize ISO BMFF / Matroska `av1C` boxes, and synthesize `av1C` directly from a raw `OBU_SEQUENCE_HEADER` or OBU bitstream.
- **IVF Container** (`Kino::AV1::IVF`): Read and write `DKIF` / `AV01` IVF streams.
- **Software & Hardware Decoder** (`Kino::AV1::Decoder`): Pure-Crystal AV1 Main profile (8-bit 4:2:0) software decoder (multi-symbol EC range decoding, CDF adaptation, superblock partitioning, intra/inter/compound prediction, 4×4–64×64 DCT/ADST/FLIPADST/IDTX transforms, deblocking, CDEF) with optional hardware acceleration via `Kino::HW::VideoDecoder` (`av01`) and automatic fallback when hardware decoding is unavailable or `hardware: false`.

## Usage

```crystal
require "kino-av1"

# Parse an IVF file and decode packets with hardware acceleration
File.open("sample.ivf", "rb") do |io|
  reader = Kino::AV1::IVF::Reader.new(io)
  decoder = Kino::AV1::Decoder.new(width: reader.header.width.to_i32, height: reader.header.height.to_i32)

  reader.each_frame.with_index do |ivf_frame, idx|
    if frame = decoder.decode_packet(ivf_frame.data, pts: ivf_frame.pts_seconds(reader.header), index: idx)
      puts "Decoded frame #{idx}: #{frame.width}x#{frame.height} (#{frame.pixel_format})"
    end
  end

  decoder.close
end
```

## License

MIT
