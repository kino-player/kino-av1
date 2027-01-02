require "./spec_helper"
require "file_utils"

# Helper MSB-first bit writer for constructing synthetic AV1 OBUs in tests.
private class TestBitWriter
  @bytes = [] of UInt8
  @cur : UInt8 = 0_u8
  @bits_in_cur : Int32 = 0

  def write_bit(bit : Int32 | Bool) : Nil
    b = bit.is_a?(Bool) ? (bit ? 1_u8 : 0_u8) : (bit & 1).to_u8
    @cur = (@cur << 1) | b
    @bits_in_cur += 1
    if @bits_in_cur == 8
      @bytes << @cur
      @cur = 0_u8
      @bits_in_cur = 0
    end
  end

  def write_bits(value : Int, n : Int32) : Nil
    (n - 1).downto(0) do |shift|
      write_bit(((value.to_u64 >> shift) & 1_u64).to_i32)
    end
  end

  def to_bytes : Bytes
    # Append AV1 trailing bit (1 followed by 0s to byte boundary)
    write_bit(1)
    while @bits_in_cur != 0
      write_bit(0)
    end
    Bytes.new(@bytes.size) { |i| @bytes[i] }
  end
end

private def build_synthetic_seq_header(
  *,
  profile : Int32 = 0,
  still_picture : Bool = false,
  reduced_still_picture_header : Bool = false,
  level_idx : Int32 = 8,
  tier : Int32 = 0,
  width : Int32 = 1920,
  height : Int32 = 1080,
  high_bitdepth : Bool = false,
  twelve_bit : Bool = false,
  mono_chrome : Bool = false,
  color_desc : Bool = true,
  primaries : Int32 = 1,
  transfer : Int32 = 1,
  matrix : Int32 = 1,
  color_range : Bool = false,
  subsampling_x : Int32 = 1,
  subsampling_y : Int32 = 1,
  chroma_pos : Int32 = 0,
  use_128x128 : Bool = true,
  enable_filter_intra : Bool = true,
  enable_cdef : Bool = true,
  enable_restoration : Bool = true,
  film_grain : Bool = false,
) : Bytes
  bw = TestBitWriter.new
  bw.write_bits(profile, 3)
  bw.write_bit(still_picture)
  bw.write_bit(reduced_still_picture_header)

  if reduced_still_picture_header
    bw.write_bits(level_idx, 5)
  else
    bw.write_bit(false)  # timing_info_present_flag
    bw.write_bit(false)  # initial_display_delay_present_flag
    bw.write_bits(0, 5)  # operating_points_cnt_minus_1
    bw.write_bits(0, 12) # operating_point_idc[0]
    bw.write_bits(level_idx, 5)
    bw.write_bit(tier) if level_idx > 7
  end

  w_bits = Math.max(1, (width - 1).bit_length)
  h_bits = Math.max(1, (height - 1).bit_length)
  bw.write_bits(w_bits - 1, 4)
  bw.write_bits(h_bits - 1, 4)
  bw.write_bits(width - 1, w_bits)
  bw.write_bits(height - 1, h_bits)

  bw.write_bit(false) unless reduced_still_picture_header # frame_id_numbers_present_flag

  bw.write_bit(use_128x128)
  bw.write_bit(enable_filter_intra)
  bw.write_bit(true) # enable_intra_edge_filter

  unless reduced_still_picture_header
    bw.write_bit(true)  # enable_interintra_compound
    bw.write_bit(true)  # enable_masked_compound
    bw.write_bit(true)  # enable_warped_motion
    bw.write_bit(true)  # enable_dual_filter
    bw.write_bit(true)  # enable_order_hint
    bw.write_bit(true)  # enable_jnt_comp
    bw.write_bit(true)  # enable_ref_frame_mvs
    bw.write_bit(true)  # seq_choose_screen_content_tools
    bw.write_bit(true)  # seq_choose_integer_mv
    bw.write_bits(6, 3) # order_hint_bits_minus_1 (7 bits)
  end

  bw.write_bit(false) # enable_superres
  bw.write_bit(enable_cdef)
  bw.write_bit(enable_restoration)

  # color_config()
  bw.write_bit(high_bitdepth)
  if profile == 2 && high_bitdepth
    bw.write_bit(twelve_bit)
  end
  bw.write_bit(mono_chrome) unless profile == 1
  bw.write_bit(color_desc)
  if color_desc
    bw.write_bits(primaries, 8)
    bw.write_bits(transfer, 8)
    bw.write_bits(matrix, 8)
  end

  if mono_chrome
    bw.write_bit(color_range)
  elsif primaries == 1 && transfer == 13 && matrix == 0
    bw.write_bit(false) # separate_uv_delta_q
  else
    bw.write_bit(color_range)
    if profile == 2 && high_bitdepth && twelve_bit
      bw.write_bit(subsampling_x)
      bw.write_bit(subsampling_y) if subsampling_x == 1
    end
    actual_sub_x = profile == 0 ? 1 : (profile == 1 ? 0 : (twelve_bit ? subsampling_x : 1))
    actual_sub_y = profile == 0 ? 1 : (profile == 1 ? 0 : (twelve_bit ? (subsampling_x == 1 ? subsampling_y : 0) : 0))
    if actual_sub_x == 1 && actual_sub_y == 1
      bw.write_bits(chroma_pos, 2)
    end
    bw.write_bit(false) # separate_uv_delta_q
  end

  bw.write_bit(film_grain)
  bw.to_bytes
end

private def ffmpeg_svtav1_available? : Bool
  return false unless File::Info.executable?("/opt/homebrew/bin/ffmpeg")
  stdout = IO::Memory.new
  status = Process.run("/opt/homebrew/bin/ffmpeg", ["-hide_banner", "-encoders"], output: stdout, error: Process::Redirect::Close)
  status.success? && stdout.to_s.includes?("libsvtav1")
end

private def encode_svtav1_ivf(width : Int32, height : Int32, frames : Int32, pix_fmt : String = "yuv420p", preset : Int32 = 12) : Bytes
  tmp = File.tempname("kino_av1_test", ".ivf")
  begin
    args = [
      "-y", "-hide_banner", "-loglevel", "error",
      "-f", "lavfi", "-i", "testsrc2=size=#{width}x#{height}:rate=30:duration=#{frames / 30.0}",
      "-frames:v", frames.to_s,
      "-pix_fmt", pix_fmt,
      "-c:v", "libsvtav1",
      "-preset", preset.to_s,
      "-f", "ivf",
      tmp,
    ]
    err = IO::Memory.new
    status = Process.run("/opt/homebrew/bin/ffmpeg", args, output: Process::Redirect::Close, error: err)
    raise "ffmpeg libsvtav1 failed: #{err}" unless status.success?
    File.read(tmp).to_slice
  ensure
    File.delete?(tmp)
  end
end

private def decode_reference_yuv420p(ivf_bytes : Bytes) : Bytes
  tmp_in = File.tempname("kino_av1_ref_in", ".ivf")
  tmp_out = File.tempname("kino_av1_ref_out", ".raw")
  begin
    File.write(tmp_in, ivf_bytes)
    args = [
      "-y", "-hide_banner", "-loglevel", "error",
      "-i", tmp_in,
      "-f", "rawvideo", "-pix_fmt", "yuv420p",
      tmp_out,
    ]
    err = IO::Memory.new
    status = Process.run("/opt/homebrew/bin/ffmpeg", args, output: Process::Redirect::Close, error: err)
    raise "ffmpeg reference decode failed: #{err}" unless status.success?
    File.read(tmp_out).to_slice
  ensure
    File.delete?(tmp_in)
    File.delete?(tmp_out)
  end
end

private def plane_psnr(a : Bytes, a_stride : Int32, b : Bytes, b_stride : Int32, width : Int32, height : Int32) : Float64
  mse = 0.0
  height.times do |y|
    width.times do |x|
      d = a[y * a_stride + x].to_i32 - b[y * b_stride + x].to_i32
      mse += (d * d).to_f64
    end
  end
  mse /= (width * height).to_f64
  return 99.99 if mse == 0.0
  10.0 * Math.log10(255.0 * 255.0 / mse)
end

describe Kino::AV1 do
  describe Kino::AV1::LEB128 do
    it "encodes and decodes single-byte and multi-byte values" do
      [0_u64, 1_u64, 127_u64, 128_u64, 16383_u64, 16384_u64, 1_000_000_u64, UInt32::MAX.to_u64].each do |val|
        encoded = Kino::AV1::LEB128.encode(val)
        decoded, len = Kino::AV1::LEB128.decode(encoded)
        decoded.should eq(val)
        len.should eq(encoded.size)
      end
    end

    it "decodes non-minimal multi-byte LEB128 representations" do
      # 0x80 0x00 encodes 0 in 2 bytes (valid per AV1 spec)
      val, len = Kino::AV1::LEB128.decode(Bytes[0x80_u8, 0x00_u8])
      val.should eq(0_u64)
      len.should eq(2)
    end

    it "raises on truncated or oversized LEB128" do
      expect_raises(Kino::AV1::Error, /Truncated/) do
        Kino::AV1::LEB128.decode(Bytes[0x81_u8, 0x82_u8])
      end
      expect_raises(Kino::AV1::Error, /exceeds maximum/) do
        Kino::AV1::LEB128.decode(Bytes[0x80_u8, 0x80_u8, 0x80_u8, 0x80_u8, 0x80_u8, 0x80_u8, 0x80_u8, 0x80_u8])
      end
    end
  end

  describe Kino::AV1::OBU do
    it "parses and splits a temporal unit into OBUs including extension headers" do
      td = Kino::AV1::OBU.build(Kino::AV1::OBUType::TemporalDelimiter, Bytes.empty)
      seq_payload = build_synthetic_seq_header(width: 640, height: 360)
      seq = Kino::AV1::OBU.build(Kino::AV1::OBUType::SequenceHeader, seq_payload)
      frame = Kino::AV1::OBU.build(
        Kino::AV1::OBUType::Frame,
        Bytes[0x10_u8, 0xAA_u8, 0xBB_u8], # show_existing=0, frame_type=0 (KeyFrame), show_frame=1
        extension_flag: true,
        temporal_id: 2_u8,
        spatial_id: 1_u8,
      )
      pad = Kino::AV1::OBU.build(Kino::AV1::OBUType::Padding, Bytes[0x00_u8, 0x00_u8])

      tu = Bytes.new(td.size + seq.size + frame.size + pad.size)
      pos = 0
      {td, seq, frame, pad}.each do |chunk|
        tu[pos, chunk.size].copy_from(chunk)
        pos += chunk.size
      end

      obus = Kino::AV1::OBU.parse_all(tu)
      obus.size.should eq(4)
      obus[0].type.should eq(Kino::AV1::OBUType::TemporalDelimiter)
      obus[0].payload.should be_empty

      obus[1].type.should eq(Kino::AV1::OBUType::SequenceHeader)
      obus[1].payload.should eq(seq_payload)

      obus[2].type.should eq(Kino::AV1::OBUType::Frame)
      obus[2].extension_flag?.should be_true
      obus[2].temporal_id.should eq(2_u8)
      obus[2].spatial_id.should eq(1_u8)
      obus[2].payload.should eq(Bytes[0x10_u8, 0xAA_u8, 0xBB_u8])

      obus[3].type.should eq(Kino::AV1::OBUType::Padding)
      obus[3].payload.size.should eq(2)

      Kino::AV1::OBU.keyframe?(obus).should be_true
      Kino::AV1::OBU.keyframe?(tu).should be_true
    end

    it "parses OBUs without size field" do
      raw = Kino::AV1::OBU.build(Kino::AV1::OBUType::Metadata, Bytes[1_u8, 2_u8, 3_u8], has_size_field: false)
      obus = Kino::AV1::OBU.parse_all(raw)
      obus.size.should eq(1)
      obus[0].has_size_field?.should be_false
      obus[0].payload.should eq(Bytes[1_u8, 2_u8, 3_u8])
      # to_bytes always emits size-delimited OBU
      sized = obus[0].to_bytes
      reparsed = Kino::AV1::OBU.parse_all(sized)
      reparsed[0].has_size_field?.should be_true
      reparsed[0].payload.should eq(Bytes[1_u8, 2_u8, 3_u8])
    end

    it "distinguishes keyframe vs inter frame vs show_existing_frame" do
      # show_existing_frame=0, frame_type=0 (KeyFrame), show_frame=1 => 0b0_00_1_0000 = 0x10
      kf = Kino::AV1::OBU.build(Kino::AV1::OBUType::Frame, Bytes[0x10_u8])
      Kino::AV1::OBU.keyframe?(kf).should be_true

      # show_existing_frame=0, frame_type=1 (InterFrame), show_frame=1 => 0b0_01_1_0000 = 0x30
      inter = Kino::AV1::OBU.build(Kino::AV1::OBUType::Frame, Bytes[0x30_u8])
      Kino::AV1::OBU.keyframe?(inter).should be_false

      # show_existing_frame=1, idx=0 => 0b1_000_0000 = 0x80
      existing = Kino::AV1::OBU.build(Kino::AV1::OBUType::FrameHeader, Bytes[0x80_u8])
      Kino::AV1::OBU.keyframe?(existing).should be_false
    end

    it "raises on forbidden bit set" do
      expect_raises(Kino::AV1::Error, /obu_forbidden_bit/) do
        Kino::AV1::OBU.parse_all(Bytes[0x8A_u8, 0x00_u8])
      end
    end
  end

  describe Kino::AV1::SequenceHeader do
    it "parses an 8-bit Main profile 1920x1080 Sequence Header" do
      payload = build_synthetic_seq_header(
        profile: 0,
        level_idx: 8,
        tier: 0,
        width: 1920,
        height: 1080,
        high_bitdepth: false,
        primaries: 1,
        transfer: 1,
        matrix: 1,
        color_range: false,
        chroma_pos: 1,
        use_128x128: true,
        enable_filter_intra: true,
        enable_cdef: true,
        enable_restoration: true,
        film_grain: true,
      )

      seq = Kino::AV1::SequenceHeader.parse(payload)
      seq.seq_profile.should eq(0_u8)
      seq.still_picture?.should be_false
      seq.reduced_still_picture_header?.should be_false
      seq.seq_level_idx.should eq([8_u8])
      seq.seq_tier.should eq([0_u8])
      seq.max_frame_width.should eq(1920)
      seq.max_frame_height.should eq(1080)
      seq.frame_id_numbers_present_flag?.should be_false
      seq.use_128x128_superblock?.should be_true
      seq.enable_filter_intra?.should be_true
      seq.enable_cdef?.should be_true
      seq.enable_restoration?.should be_true
      seq.film_grain_params_present?.should be_true

      cc = seq.color_config
      cc.high_bitdepth?.should be_false
      cc.twelve_bit?.should be_false
      cc.bit_depth.should eq(8)
      cc.mono_chrome?.should be_false
      cc.color_primaries.should eq(1_u8)
      cc.transfer_characteristics.should eq(1_u8)
      cc.matrix_coefficients.should eq(1_u8)
      cc.color_range?.should be_false
      cc.subsampling_x.should eq(1_u8)
      cc.subsampling_y.should eq(1_u8)
      cc.chroma_sample_position.should eq(1_u8)
    end

    it "parses a 10-bit Main profile 3840x2160 HDR Sequence Header" do
      payload = build_synthetic_seq_header(
        profile: 0,
        level_idx: 13,
        tier: 1,
        width: 3840,
        height: 2160,
        high_bitdepth: true,
        primaries: 9, # BT.2020
        transfer: 16, # PQ (SMPTE 2084)
        matrix: 9,    # BT.2020 NCL
        color_range: false,
        chroma_pos: 2, # Colocated
      )

      seq = Kino::AV1::SequenceHeader.parse(payload)
      seq.seq_profile.should eq(0_u8)
      seq.seq_level_idx_0.should eq(13_u8)
      seq.seq_tier_0.should eq(1_u8)
      seq.max_frame_width.should eq(3840)
      seq.max_frame_height.should eq(2160)
      seq.bit_depth.should eq(10)
      seq.color_config.high_bitdepth?.should be_true
      seq.color_config.twelve_bit?.should be_false
      seq.color_config.color_primaries.should eq(9_u8)
      seq.color_config.transfer_characteristics.should eq(16_u8)
      seq.color_config.matrix_coefficients.should eq(9_u8)
      seq.color_config.chroma_sample_position.should eq(2_u8)
    end

    it "parses a 12-bit Professional profile Sequence Header" do
      payload = build_synthetic_seq_header(
        profile: 2,
        level_idx: 12,
        width: 1280,
        height: 720,
        high_bitdepth: true,
        twelve_bit: true,
        subsampling_x: 1,
        subsampling_y: 0,
        color_range: true,
      )

      seq = Kino::AV1::SequenceHeader.parse(payload)
      seq.seq_profile.should eq(2_u8)
      seq.bit_depth.should eq(12)
      seq.color_config.high_bitdepth?.should be_true
      seq.color_config.twelve_bit?.should be_true
      seq.color_config.subsampling_x.should eq(1_u8)
      seq.color_config.subsampling_y.should eq(0_u8)
      seq.color_config.full_range?.should be_true
    end

    it "parses a reduced_still_picture_header Sequence Header" do
      payload = build_synthetic_seq_header(
        profile: 0,
        still_picture: true,
        reduced_still_picture_header: true,
        level_idx: 4,
        width: 512,
        height: 512,
      )

      seq = Kino::AV1::SequenceHeader.parse(payload)
      seq.still_picture?.should be_true
      seq.reduced_still_picture_header?.should be_true
      seq.max_frame_width.should eq(512)
      seq.max_frame_height.should eq(512)

      # With reduced_still_picture_header, any frame is always a keyframe
      fh = Kino::AV1::FrameHeader.parse(Bytes.empty, seq)
      fh.keyframe?.should be_true
    end
  end

  describe Kino::AV1::AV1C do
    it "parses, serializes, and round-trips av1C box payloads" do
      cfg = Kino::AV1::AV1C.new(
        seq_profile: 0_u8,
        seq_level_idx_0: 8_u8,
        seq_tier_0: 1_u8,
        high_bitdepth: true,
        twelve_bit: false,
        monochrome: false,
        chroma_subsampling_x: 1_u8,
        chroma_subsampling_y: 1_u8,
        chroma_sample_position: 2_u8,
        initial_presentation_delay_present: true,
        initial_presentation_delay_minus_one: 3_u8,
        config_obus: Bytes[0x0A_u8, 0x01_u8, 0x00_u8],
      )

      raw = cfg.to_bytes
      raw[0].should eq(0x81_u8)
      raw.size.should eq(7)

      parsed = Kino::AV1::AV1C.parse(raw)
      parsed.version.should eq(1_u8)
      parsed.seq_profile.should eq(0_u8)
      parsed.seq_level_idx_0.should eq(8_u8)
      parsed.seq_tier_0.should eq(1_u8)
      parsed.high_bitdepth?.should be_true
      parsed.twelve_bit?.should be_false
      parsed.bit_depth.should eq(10)
      parsed.monochrome?.should be_false
      parsed.chroma_subsampling_x.should eq(1_u8)
      parsed.chroma_subsampling_y.should eq(1_u8)
      parsed.chroma_sample_position.should eq(2_u8)
      parsed.initial_presentation_delay_present?.should be_true
      parsed.initial_presentation_delay_minus_one.should eq(3_u8)
      parsed.config_obus.should eq(Bytes[0x0A_u8, 0x01_u8, 0x00_u8])
    end

    it "synthesizes av1C directly from a raw OBU_SEQUENCE_HEADER" do
      seq_payload = build_synthetic_seq_header(
        profile: 0,
        level_idx: 9,
        tier: 1,
        width: 1280,
        height: 720,
        high_bitdepth: true,
        chroma_pos: 1,
      )
      seq_obu_bytes = Kino::AV1::OBU.build(Kino::AV1::OBUType::SequenceHeader, seq_payload)

      av1c = Kino::AV1::AV1C.from_bitstream(seq_obu_bytes).not_nil!
      av1c.seq_profile.should eq(0_u8)
      av1c.seq_level_idx_0.should eq(9_u8)
      av1c.seq_tier_0.should eq(1_u8)
      av1c.bit_depth.should eq(10)
      av1c.chroma_subsampling_x.should eq(1_u8)
      av1c.chroma_subsampling_y.should eq(1_u8)
      av1c.chroma_sample_position.should eq(1_u8)
      av1c.config_obus.should eq(seq_obu_bytes)

      reparsed = Kino::AV1::AV1C.parse(av1c.to_bytes)
      embedded_seq = reparsed.sequence_header.not_nil!
      embedded_seq.max_frame_width.should eq(1280)
      embedded_seq.max_frame_height.should eq(720)
      embedded_seq.bit_depth.should eq(10)
    end

    it "rejects invalid av1C marker/version or truncated data" do
      expect_raises(Kino::AV1::Error, /Truncated/) do
        Kino::AV1::AV1C.parse(Bytes[0x81_u8, 0x00_u8])
      end
      expect_raises(Kino::AV1::Error, /Invalid av1C/) do
        Kino::AV1::AV1C.parse(Bytes[0x01_u8, 0x00_u8, 0x00_u8, 0x00_u8])
      end
    end
  end

  describe Kino::AV1::IVF do
    it "round-trips AV01 frames through IVF Writer and Reader" do
      frames = [
        Kino::AV1::IVF::Frame.new(0_u64, Bytes[0x12_u8, 0x00_u8, 0x0A_u8, 0x01_u8, 0xFF_u8]),
        Kino::AV1::IVF::Frame.new(1_u64, Bytes[0x32_u8, 0x02_u8, 0x30_u8, 0x01_u8]),
        Kino::AV1::IVF::Frame.new(2_u64, Bytes[0x32_u8, 0x02_u8, 0x30_u8, 0x02_u8]),
      ]

      ivf_bytes = Kino::AV1::IVF.write(frames, width: 320, height: 240, timebase_den: 60_u32, timebase_num: 1_u32)
      reader = Kino::AV1::IVF::Reader.new(ivf_bytes)

      reader.header.fourcc.should eq("AV01")
      reader.header.width.should eq(320_u16)
      reader.header.height.should eq(240_u16)
      reader.header.timebase_den.should eq(60_u32)
      reader.header.timebase_num.should eq(1_u32)
      reader.header.frame_count.should eq(3_u32)
      reader.header.fps.should eq(60.0)

      read_frames = reader.read_all
      read_frames.size.should eq(3)
      read_frames.each_with_index do |f, i|
        f.pts.should eq(frames[i].pts)
        f.data.should eq(frames[i].data)
      end
      read_frames[1].pts_seconds(reader.header).should be_close(1.0 / 60.0, 1e-6)
    end

    it "raises on invalid IVF signature" do
      expect_raises(Kino::AV1::Error, /Invalid IVF signature/) do
        Kino::AV1::IVF::Header.parse(Bytes.new(32, 0_u8))
      end
    end

    it "supports block-scoped Writer.open with idempotent auto-finish and return value" do
      io = IO::Memory.new
      captured : Kino::AV1::IVF::Writer? = nil
      ret = Kino::AV1::IVF::Writer.open(io, 320, 240, timebase_den: 30_u32, timebase_num: 1_u32) do |writer|
        captured = writer
        writer.finished?.should be_false
        writer.write_frame(Bytes[0x12_u8, 0x00_u8], pts: 0_u64)
        writer.write_frame(Bytes[0x32_u8, 0x01_u8], pts: 1_u64)
        :ivf_ok
      end
      ret.should eq(:ivf_ok)
      captured.not_nil!.finished?.should be_true

      reader = Kino::AV1::IVF::Reader.new(io.to_slice)
      reader.header.frame_count.should eq(2_u32)
      reader.read_all.size.should eq(2)

      # Manual finish inside block is idempotent
      io2 = IO::Memory.new
      Kino::AV1::IVF::Writer.open(io2, 160, 120) do |writer|
        writer.write_frame(Bytes[0x12_u8], pts: 0_u64)
        writer.finish
        writer.finished?.should be_true
      end
      Kino::AV1::IVF::Reader.new(io2.to_slice).header.frame_count.should eq(1_u32)

      # Exception does not call finish
      err_writer : Kino::AV1::IVF::Writer? = nil
      expect_raises(Exception, "boom") do
        Kino::AV1::IVF::Writer.open(IO::Memory.new, 160, 120) do |writer|
          err_writer = writer
          writer.write_frame(Bytes[0x12_u8], pts: 0_u64)
          raise "boom"
        end
      end
      err_writer.not_nil!.finished?.should be_false
    end
  end

  describe Kino::AV1::Decoder do
    it "extracts metadata from av1C and uses pure-Crystal software decoder when hardware is disabled" do
      seq_payload = build_synthetic_seq_header(width: 320, height: 180, high_bitdepth: true)
      seq_obu = Kino::AV1::OBU.build(Kino::AV1::OBUType::SequenceHeader, seq_payload)
      av1c = Kino::AV1::AV1C.from_bitstream(seq_obu).not_nil!.to_bytes

      decoder = Kino::AV1::Decoder.new(av1c, hardware: false)
      decoder.hardware_active?.should be_false
      decoder.width.should eq(320)
      decoder.height.should eq(180)
      decoder.profile.should eq(0)
      decoder.bit_depth.should eq(10)
      decoder.sequence_header.should_not be_nil
      decoder.closed?.should be_false

      # Sequence-header-only packet returns nil (no displayable frame OBU)
      decoder.decode_packet(seq_obu).should be_nil

      decoder.close
      decoder.closed?.should be_true

      expect_raises(Kino::AV1::Error, /closed/i) do
        decoder.decode_packet(seq_obu)
      end
    end

    it "parses real SVT-AV1 8-bit and 10-bit IVF bitstreams and decodes via kino-hw when supported" do
      next unless ffmpeg_svtav1_available?

      # 1. 8-bit SVT-AV1 stream
      ivf_8bit = encode_svtav1_ivf(160, 120, 6, "yuv420p")
      reader8 = Kino::AV1::IVF::Reader.new(ivf_8bit)
      reader8.header.fourcc.should eq("AV01")
      reader8.header.width.should eq(160_u16)
      reader8.header.height.should eq(120_u16)

      frames8 = reader8.read_all
      frames8.size.should eq(6)

      first_obus = Kino::AV1::OBU.parse_all(frames8[0].data)
      first_obus.any?(&.type.sequence_header?).should be_true
      Kino::AV1::OBU.keyframe?(first_obus).should be_true

      seq8 = Kino::AV1::SequenceHeader.from_bitstream(frames8[0].data).not_nil!
      seq8.seq_profile.should eq(0_u8)
      seq8.max_frame_width.should eq(160)
      seq8.max_frame_height.should eq(120)
      seq8.bit_depth.should eq(8)
      seq8.color_config.subsampling_x.should eq(1_u8)
      seq8.color_config.subsampling_y.should eq(1_u8)

      av1c8 = Kino::AV1::AV1C.from_bitstream(frames8[0].data).not_nil!
      av1c8_reparsed = Kino::AV1::AV1C.parse(av1c8.to_bytes)
      av1c8_reparsed.bit_depth.should eq(8)
      av1c8_reparsed.sequence_header.not_nil!.max_frame_width.should eq(160)

      # 2. 10-bit SVT-AV1 stream
      ivf_10bit = encode_svtav1_ivf(160, 120, 3, "yuv420p10le")
      frames10 = Kino::AV1::IVF::Reader.new(ivf_10bit).read_all
      seq10 = Kino::AV1::SequenceHeader.from_bitstream(frames10[0].data).not_nil!
      seq10.seq_profile.should eq(0_u8)
      seq10.max_frame_width.should eq(160)
      seq10.max_frame_height.should eq(120)
      seq10.bit_depth.should eq(10)
      seq10.color_config.high_bitdepth?.should be_true

      # 3. Kino::AV1::Decoder integration (auto-synthesizing av1C from stream)
      decoder = Kino::AV1::Decoder.new
      if Kino::HW.decode_supported?("av01")
        decoded_count = 0
        frames8.each_with_index do |ivf_frame, idx|
          if frame = decoder.decode_packet(ivf_frame.data, pts: ivf_frame.pts_seconds(reader8.header), index: idx)
            frame.width.should eq(160)
            frame.height.should eq(120)
            frame.pixel_format.should eq(Kino::Video::PixelFormat::NV12)
            decoded_count += 1
          end
        end
        decoder.hardware_active?.should be_true
        decoder.width.should eq(160)
        decoder.height.should eq(120)
        decoder.bit_depth.should eq(8)
        decoded_count.should be > 0

        decoder.reset
        decoder.closed?.should be_false
      else
        decoded_count = 0
        frames8.each_with_index do |ivf_frame, idx|
          if frame = decoder.decode_packet(ivf_frame.data, pts: ivf_frame.pts_seconds(reader8.header), index: idx)
            frame.width.should eq(160)
            frame.height.should eq(120)
            frame.pixel_format.should eq(Kino::Video::PixelFormat::I420)
            decoded_count += 1
          end
        end
        decoder.hardware_active?.should be_false
        decoder.width.should eq(160)
        decoder.height.should eq(120)
        decoder.bit_depth.should eq(8)
        decoder.sequence_header.should_not be_nil
        decoder.codec_config.should_not be_empty
        decoded_count.should eq(6)
      end
      decoder.close
      decoder.closed?.should be_true
    end

    it "decodes 8-bit 4:2:0 Main profile AV1 streams in pure Crystal (hardware: false) matching ffmpeg reference" do
      next unless ffmpeg_svtav1_available?

      width = 320
      height = 240
      num_frames = 25
      ivf_bytes = encode_svtav1_ivf(width, height, num_frames, "yuv420p", preset: 8)
      ref_raw = decode_reference_yuv420p(ivf_bytes)

      reader = Kino::AV1::IVF::Reader.new(ivf_bytes)
      ivf_frames = reader.read_all
      ivf_frames.size.should eq(num_frames)

      decoder = Kino::AV1::Decoder.new(hardware: false)
      decoder.hardware_active?.should be_false

      y_sz = width * height
      uv_sz = (width // 2) * (height // 2)
      frame_sz = y_sz + uv_sz * 2

      decoded_frames = [] of Kino::Video::Frame
      ivf_frames.each_with_index do |ivf_frame, idx|
        if frame = decoder.decode_packet(ivf_frame.data, pts: ivf_frame.pts_seconds(reader.header), index: idx)
          frame.width.should eq(width)
          frame.height.should eq(height)
          frame.pixel_format.should eq(Kino::Video::PixelFormat::I420)
          decoded_frames << frame
        end
      end

      decoded_frames.size.should eq(num_frames)
      decoder.hardware_active?.should be_false
      decoder.width.should eq(width)
      decoder.height.should eq(height)
      decoder.bit_depth.should eq(8)

      decoded_frames.each_with_index do |frame, i|
        ref_y = ref_raw[i * frame_sz, y_sz]
        ref_u = ref_raw[i * frame_sz + y_sz, uv_sz]
        ref_v = ref_raw[i * frame_sz + y_sz + uv_sz, uv_sz]

        plane_psnr(frame.planes[0], frame.strides[0], ref_y, width, width, height).should be >= 38.0
        plane_psnr(frame.planes[1], frame.strides[1], ref_u, width // 2, width // 2, height // 2).should be >= 38.0
        plane_psnr(frame.planes[2], frame.strides[2], ref_v, width // 2, width // 2, height // 2).should be >= 38.0
      end

      # Verify reset cleanly re-decodes frame 0 identically
      decoder.reset
      first_again = decoder.decode_packet(ivf_frames[0].data).not_nil!
      first_again.planes.should eq(decoded_frames[0].planes)

      decoder.close
      decoder.closed?.should be_true
    end

    it "raises a clear error when software decoding unsupported 10-bit streams" do
      next unless ffmpeg_svtav1_available?

      ivf_10bit = encode_svtav1_ivf(160, 120, 1, "yuv420p10le")
      frames10 = Kino::AV1::IVF::Reader.new(ivf_10bit).read_all

      decoder = Kino::AV1::Decoder.new(hardware: false)
      expect_raises(Kino::AV1::Error, /8-bit 4:2:0/) do
        decoder.decode_packet(frames10[0].data)
      end
      decoder.close
    end

    it "supports block-scoped .open with auto-close and return value" do
      captured : Kino::AV1::Decoder? = nil
      ret = Kino::AV1::Decoder.open(hardware: false) do |dec|
        captured = dec
        dec.closed?.should be_false
        :av1_ok
      end
      ret.should eq(:av1_ok)
      captured.not_nil!.closed?.should be_true

      # Manual close inside block is safely idempotent
      Kino::AV1::Decoder.open(hardware: false) do |dec|
        dec.close
        dec.closed?.should be_true
      end

      # Closes on exception
      err_dec : Kino::AV1::Decoder? = nil
      expect_raises(Exception, "boom") do
        Kino::AV1::Decoder.open(hardware: false) do |dec|
          err_dec = dec
          raise "boom"
        end
      end
      err_dec.not_nil!.closed?.should be_true
    end
  end

  describe "Kino::AV1::Encoder.open" do
    it "supports block-scoped .open with auto-close and return value" do
      captured : Kino::AV1::Encoder? = nil
      ret = Kino::AV1::Encoder.open(64, 64, hardware: false) do |enc|
        captured = enc
        enc.closed?.should be_false
        :av1_enc_ok
      end
      ret.should eq(:av1_enc_ok)
      captured.not_nil!.closed?.should be_true

      Kino::AV1::Encoder.open(64, 64, hardware: false) do |enc|
        enc.close
        enc.closed?.should be_true
      end

      err_enc : Kino::AV1::Encoder? = nil
      expect_raises(Exception, "boom") do
        Kino::AV1::Encoder.open(64, 64, hardware: false) do |enc|
          err_enc = enc
          raise "boom"
        end
      end
      err_enc.not_nil!.closed?.should be_true
    end
  end
end
