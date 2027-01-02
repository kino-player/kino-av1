require "./spec_helper"

private def make_test_rgba_frame(width : Int32, height : Int32, seed : Int32 = 0) : {Kino::Video::Frame, Bytes}
  rgba = Bytes.new(width * height * 4)
  height.times do |y|
    width.times do |x|
      off = (y * width + x) * 4
      r = ((x * 220 // Math.max(1, width - 1)) + ((seed * 23) & 63)) & 255
      g = ((y * 220 // Math.max(1, height - 1)) + (((x + y) >> 2) & 31)) & 255
      b = (255 - ((x + y) * 180 // Math.max(1, width + height - 2))).clamp(0, 255)
      if ((x // 24) + (y // 24)) % 5 == 0
        r = (r + 40).clamp(0, 255)
        b = (b - 30).clamp(0, 255)
      end
      rgba[off] = r.to_u8
      rgba[off + 1] = g.to_u8
      rgba[off + 2] = b.to_u8
      rgba[off + 3] = 255_u8
    end
  end
  {Kino::Video::Frame.from_rgba(rgba, width, height), rgba}
end

private def rgb_psnr(a : Bytes, b : Bytes, width : Int32, height : Int32) : Float64
  mse = 0.0
  (width * height).times do |i|
    off = i * 4
    dr = a[off].to_i32 - b[off].to_i32
    dg = a[off + 1].to_i32 - b[off + 1].to_i32
    db = a[off + 2].to_i32 - b[off + 2].to_i32
    mse += (dr * dr + dg * dg + db * db).to_f64
  end
  mse /= (width * height * 3).to_f64
  return 99.99 if mse == 0.0
  10.0 * Math.log10(255.0 * 255.0 / mse)
end

private def ffmpeg_libdav1d_decode_ivf_rgba(ivf_bytes : Bytes) : Bytes?
  ffmpeg = Process.find_executable("ffmpeg")
  return nil unless ffmpeg

  tmp_in = File.tempname("kino_av1_enc_spec", ".ivf")
  tmp_out = File.tempname("kino_av1_enc_spec", ".rgba")
  begin
    File.write(tmp_in, ivf_bytes)
    err = IO::Memory.new
    status = Process.run(
      ffmpeg,
      [
        "-y", "-hide_banner", "-loglevel", "error",
        "-c:v", "libdav1d",
        "-i", tmp_in,
        "-f", "rawvideo", "-pix_fmt", "rgba",
        tmp_out,
      ],
      output: Process::Redirect::Close,
      error: err,
    )
    raise "ffmpeg libdav1d failed: #{err}" unless status.success?
    err_str = err.to_s
    raise "ffmpeg libdav1d reported errors: #{err_str}" unless err_str.empty?
    File.read(tmp_out).to_slice
  ensure
    File.delete?(tmp_in)
    File.delete?(tmp_out)
  end
end

describe Kino::AV1::SymbolEncoder do
  it "round-trips symbols, booleans, literals, ns, and golomb values with SymbolDecoder" do
    [true, false].each do |disable_cdf_update|
      enc_cdf = Kino::AV1::CdfContext.new(40)
      dec_cdf = Kino::AV1::CdfContext.new(40)
      enc = Kino::AV1::SymbolEncoder.new(disable_cdf_update: disable_cdf_update)

      rng = Random.new(12345)
      syms = Array(Int32).new(200) { rng.rand(13) }
      bools = Array(Int32).new(100) { rng.rand(2) }
      adapt_bools = Array(Int32).new(100) { rng.rand(2) }
      lits = Array(Int32).new(50) { rng.rand(256) }
      ns_vals = Array(Int32).new(50) { rng.rand(7) }
      golombs = [0, 1, 2, 3, 4, 7, 15, 31, 64, 127, 500, 4095]

      syms.each { |s| enc.write_symbol(s, enc_cdf.kf_y_mode(0, 0), 12) }
      bools.each { |b| enc.write_bool(b) }
      adapt_bools.each { |b| enc.write_bool_adapt(b, enc_cdf.skip(0)) }
      lits.each { |v| enc.write_literal(v, 8) }
      ns_vals.each { |v| enc.write_ns(v, 7) }
      golombs.each { |v| enc.write_golomb(v) }

      bytes = enc.finish
      bytes.should_not be_empty

      dec = Kino::AV1::SymbolDecoder.new(bytes, disable_cdf_update: disable_cdf_update)
      syms.each { |s| dec.read_symbol(dec_cdf.kf_y_mode(0, 0), 12).should eq(s) }
      bools.each { |b| dec.read_bool.should eq(b) }
      adapt_bools.each { |b| dec.read_bool_adapt(dec_cdf.skip(0)).should eq(b) }
      lits.each { |v| dec.read_literal(8).should eq(v) }
      ns_vals.each { |v| dec.read_ns(7).should eq(v) }
      golombs.each { |v| dec.read_golomb.should eq(v) }
    end
  end
end

describe Kino::AV1::SoftwareEncoder do
  it "produces valid av1C config, Sequence Header, and OBU temporal units" do
    enc = Kino::AV1::SoftwareEncoder.new(128, 96, fps: 30, bitrate: 1_000_000, qindex: 40)
    enc.width.should eq(128)
    enc.height.should eq(96)
    enc.fps.should eq(30)
    enc.bitrate.should eq(1_000_000)
    enc.qindex.should eq(40)
    enc.closed?.should be_false

    av1c = Kino::AV1::AV1C.parse(enc.av1c_config)
    av1c.version.should eq(1_u8)
    av1c.seq_profile.should eq(0_u8)
    av1c.bit_depth.should eq(8)
    av1c.chroma_subsampling_x.should eq(1_u8)
    av1c.chroma_subsampling_y.should eq(1_u8)

    seq = av1c.sequence_header.not_nil!
    seq.max_frame_width.should eq(128)
    seq.max_frame_height.should eq(96)
    seq.use_128x128_superblock?.should be_false
    seq.enable_cdef?.should be_false
    seq.enable_restoration?.should be_false
    seq.enable_superres?.should be_false
    seq.enable_order_hint?.should be_false

    frame, _ = make_test_rgba_frame(128, 96)
    samples = enc.encode_frame(frame)
    samples.size.should eq(1)
    samples[0].keyframe.should be_true

    obus = Kino::AV1::OBU.parse_all(samples[0].data)
    obus.size.should eq(2)
    obus[0].type.should eq(Kino::AV1::OBUType::SequenceHeader)
    obus[0].has_size_field?.should be_true
    obus[1].type.should eq(Kino::AV1::OBUType::Frame)
    obus[1].has_size_field?.should be_true
    Kino::AV1::OBU.keyframe?(obus).should be_true

    enc.close
    enc.closed?.should be_true
    expect_raises(Kino::AV1::Error, /closed/i) do
      enc.encode_frame(frame)
    end
  end

  it "round-trips RGBA8 frames across 128x96, 320x240, and non-16-aligned 322x242 through SoftwareDecoder, VA-API, and ffmpeg libdav1d with > 32 dB PSNR" do
    [{128, 96}, {320, 240}, {322, 242}].each do |w, h|
      frame, orig_rgba = make_test_rgba_frame(w, h)
      enc = Kino::AV1::SoftwareEncoder.new(w, h, fps: 30, qindex: 40)
      samples = enc.encode_frame(frame)
      samples.size.should eq(1)
      tu = samples[0].data

      # (a) SoftwareDecoder
      sw_dec = Kino::AV1::Decoder.new(enc.av1c_config, hardware: false)
      sw_out = sw_dec.decode_packet(tu).not_nil!
      sw_out.width.should eq(w)
      sw_out.height.should eq(h)
      rgb_psnr(orig_rgba, sw_out.to_rgba, w, h).should be > 32.0
      sw_dec.close

      # (b) Hardware decoder (VA-API / VideoToolbox / etc.) when supported
      if Kino::HW.decode_supported?("av01")
        hw_dec = Kino::HW::VideoDecoder.new("av01", enc.av1c_config, width: w, height: h)
        hw_out = hw_dec.decode_sample(tu, keyframe: true).not_nil!
        hw_out.width.should eq(w)
        hw_out.height.should eq(h)
        rgb_psnr(orig_rgba, hw_out.to_rgba, w, h).should be > 32.0
        hw_dec.close
      end

      # (c) ffmpeg libdav1d via IVF with FourCC "AV01"
      ivf = Kino::AV1::IVF.write([Kino::AV1::IVF::Frame.new(0_u64, tu)], w, h, fourcc: "AV01")
      if ff_rgba = ffmpeg_libdav1d_decode_ivf_rgba(ivf)
        ff_rgba.size.should eq(w * h * 4)
        rgb_psnr(orig_rgba, ff_rgba, w, h).should be > 32.0
      end

      enc.close
    end
  end

  it "accepts I420 and NV12 input frames and supports lossless qindex=0" do
    w = 128
    h = 96
    rgba_frame, _ = make_test_rgba_frame(w, h, seed: 3)
    uv_w = w // 2
    uv_h = h // 2

    y_buf = Bytes.new(w * h)
    u_buf = Bytes.new(uv_w * uv_h)
    v_buf = Bytes.new(uv_w * uv_h)
    rgba_frame.to_i420(y_buf, u_buf, v_buf)
    i420_frame = Kino::Video::Frame.new(w, h, Kino::Video::PixelFormat::I420, [y_buf, u_buf, v_buf], [w, uv_w, uv_w])

    nv12_y = Bytes.new(w * h)
    nv12_uv = Bytes.new(uv_w * 2 * uv_h)
    rgba_frame.to_nv12(nv12_y, nv12_uv)
    nv12_frame = Kino::Video::Frame.new(w, h, Kino::Video::PixelFormat::NV12, [nv12_y, nv12_uv], [w, uv_w * 2])

    # Lossless I420 round-trip (0 pixel diff across Y, U, V)
    enc_lossless = Kino::AV1::SoftwareEncoder.new(w, h, qindex: 0)
    tu_lossless = enc_lossless.encode_frame(i420_frame)[0].data
    dec = Kino::AV1::Decoder.new(enc_lossless.av1c_config, hardware: false)
    out_lossless = dec.decode_packet(tu_lossless).not_nil!

    h.times do |y|
      w.times do |x|
        out_lossless.planes[0][y * out_lossless.strides[0] + x].should eq(y_buf[y * w + x])
      end
    end
    uv_h.times do |y|
      uv_w.times do |x|
        out_lossless.planes[1][y * out_lossless.strides[1] + x].should eq(u_buf[y * uv_w + x])
        out_lossless.planes[2][y * out_lossless.strides[2] + x].should eq(v_buf[y * uv_w + x])
      end
    end
    dec.close
    enc_lossless.close

    # Lossy NV12 round-trip
    enc_nv12 = Kino::AV1::SoftwareEncoder.new(w, h, qindex: 40)
    tu_nv12 = enc_nv12.encode_frame(nv12_frame)[0].data
    dec2 = Kino::AV1::Decoder.new(enc_nv12.av1c_config, hardware: false)
    out_nv12 = dec2.decode_packet(tu_nv12).not_nil!
    rgb_psnr(nv12_frame.to_rgba, out_nv12.to_rgba, w, h).should be > 35.0
    dec2.close
    enc_nv12.close
  end
end

describe Kino::AV1::Encoder do
  it "encodes with hardware: false (software fallback) and hardware: true (hardware-priority)" do
    w = 320
    h = 240
    frame, orig_rgba = make_test_rgba_frame(w, h, seed: 5)

    # 1. Forced software mode
    sw_enc = Kino::AV1::Encoder.new(w, h, fps: 30, hardware: false, qindex: 40)
    sw_enc.hardware_accelerated?.should be_false
    sw_enc.closed?.should be_false
    sw_enc.av1c_config.should_not be_empty

    sw_samples = sw_enc.encode_frame(frame)
    sw_samples.size.should eq(1)
    sw_samples[0].keyframe.should be_true

    sw_dec = Kino::AV1::Decoder.new(sw_enc.av1c_config, hardware: false)
    sw_out = sw_dec.decode_packet(sw_samples[0].data).not_nil!
    rgb_psnr(orig_rgba, sw_out.to_rgba, w, h).should be > 32.0
    sw_dec.close

    sw_ivf = Kino::AV1::IVF.write([Kino::AV1::IVF::Frame.new(0_u64, sw_samples[0].data)], w, h, fourcc: "AV01")
    if ff_rgba = ffmpeg_libdav1d_decode_ivf_rgba(sw_ivf)
      rgb_psnr(orig_rgba, ff_rgba, w, h).should be > 32.0
    end

    sw_enc.close
    sw_enc.closed?.should be_true
    expect_raises(Kino::AV1::Error, /closed/i) do
      sw_enc.encode_frame(frame)
    end

    # 2. Hardware-priority mode
    hw_enc = Kino::AV1::Encoder.new(w, h, fps: 30, hardware: true, qindex: 40)
    hw_enc.hardware_accelerated?.should eq(Kino::HW.encode_supported?("av01"))
    hw_enc.av1c_config.should_not be_empty

    hw_samples = hw_enc.encode_frame(frame)
    hw_samples.should_not be_empty
    hw_samples[0].keyframe.should be_true

    hw_ivf = Kino::AV1::IVF.write([Kino::AV1::IVF::Frame.new(0_u64, hw_samples[0].data)], w, h, fourcc: "AV01")
    if ff_rgba = ffmpeg_libdav1d_decode_ivf_rgba(hw_ivf)
      rgb_psnr(orig_rgba, ff_rgba, w, h).should be > 32.0
    end

    hw_enc.close
    hw_enc.closed?.should be_true
  end
end
