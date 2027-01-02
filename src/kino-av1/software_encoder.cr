module Kino::AV1
  # Pure-Crystal AV1 Profile 0 (Main, 8-bit 4:2:0) software video encoder.
  #
  # Encodes `NV12`, `I420`, or `RGBA8` `Kino::Video::Frame`s into valid AV1 temporal
  # units (`OBU_SEQUENCE_HEADER` + `OBU_FRAME` with `obu_has_size_field = 1`),
  # decodable by `Kino::AV1::SoftwareDecoder`, hardware AV1 decoders (`Kino::HW::VideoDecoder`),
  # and reference decoders (`libdav1d` / `ffmpeg`).
  class SoftwareEncoder
    include Constants

    alias EncodedSample = Kino::HW::VideoEncoder::EncodedSample

    # Candidate intra prediction modes evaluated on 8x8 luma blocks.
    private LUMA_CANDIDATE_MODES = StaticArray[DC_PRED, V_PRED, H_PRED, PAETH_PRED, SMOOTH_PRED]

    # Simple MSB-first raw bit writer for Sequence Header and Uncompressed Frame Header.
    private class BitWriter
      @bytes : Array(UInt8)
      @cur : UInt8 = 0_u8
      @bits_in_cur : Int32 = 0

      def initialize(capacity : Int32 = 64)
        @bytes = Array(UInt8).new(capacity)
      end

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

      def write_bool(v : Bool) : Nil
        write_bit(v ? 1 : 0)
      end

      # Pads with `0` bits to the next byte boundary (`byte_alignment()`).
      def byte_align : Nil
        while @bits_in_cur != 0
          write_bit(0)
        end
      end

      # Appends AV1 `trailing_bits()` (`1` bit followed by `0` bits to byte boundary).
      def trailing_bits : Nil
        write_bit(1)
        byte_align
      end

      def to_bytes : Bytes
        Bytes.new(@bytes.size) { |i| @bytes[i] }
      end
    end

    getter width : Int32
    getter height : Int32
    getter fps : Int32
    getter bitrate : Int32
    getter qindex : Int32
    getter av1c_config : Bytes
    getter? closed : Bool = false

    @mi_cols : Int32
    @mi_rows : Int32
    @sb_cols : Int32
    @sb_rows : Int32
    @uv_width : Int32
    @uv_height : Int32
    @lossless : Bool

    @seq_header_obu : Bytes
    @frame_header_bytes : Bytes

    # Static default CDF context (kept immutable because `disable_cdf_update = 1`)
    @cdf : CdfContext
    @ec : SymbolEncoder
    @fb : FrameBuffer

    # Edge-padded source planes matching FrameBuffer strides
    @src_y : Bytes
    @src_u : Bytes
    @src_v : Bytes

    # Per-tile neighbor contexts (1x1 tile, reset per frame / SB row)
    @above_part : Array(UInt8)
    @left_part : Array(UInt8)
    @above_skip : Array(UInt8)
    @left_skip : Array(UInt8)
    @above_ymode : Array(UInt8)
    @left_ymode : Array(UInt8)
    @above_level : StaticArray(Array(UInt8), 3)
    @left_level : StaticArray(Array(UInt8), 3)
    @above_dc : StaticArray(Array(Int8), 3)
    @left_dc : StaticArray(Array(Int8), 3)

    # Scratch buffers for transforms, quantization, and coefficient coding
    @y_qcoeffs : Slice(Int32)
    @u_qcoeffs : Slice(Int32)
    @v_qcoeffs : Slice(Int32)
    @dq_coeffs : Slice(Int32)
    @tx_tmp : Slice(Int32)
    @fdct_buf : Slice(Int32)
    @levels : Slice(UInt8)

    def initialize(
      @width : Int32,
      @height : Int32,
      *,
      @fps : Int32 = 30,
      @bitrate : Int32 = 2_000_000,
      @qindex : Int32 = 40,
    )
      raise ArgumentError.new("Video dimensions must be positive (got #{@width}x#{@height})") unless @width > 0 && @height > 0
      raise ArgumentError.new("Video dimensions exceed single-tile AV1 limit 4096x2304 (got #{@width}x#{@height})") if @width > MAX_TILE_WIDTH || (@width.to_i64 * @height.to_i64) > MAX_TILE_AREA.to_i64

      @qindex = Constants.clamp(@qindex, 0, 255)
      @lossless = @qindex == 0

      @mi_cols = 2 * ((@width + 7) >> 3)
      @mi_rows = 2 * ((@height + 7) >> 3)
      @sb_cols = (@mi_cols + 15) >> 4
      @sb_rows = (@mi_rows + 15) >> 4
      @uv_width = (@width + 1) >> 1
      @uv_height = (@height + 1) >> 1

      @seq_header_obu = build_sequence_header_obu
      seq_obu = OBU.parse_one(@seq_header_obu)[0]
      @av1c_config = AV1C.from_sequence_header_obu(seq_obu).to_bytes
      @frame_header_bytes = build_frame_header_bytes

      @cdf = CdfContext.new(@qindex)
      @ec = SymbolEncoder.new(disable_cdf_update: true)
      @fb = FrameBuffer.new(@width, @height)

      @src_y = Bytes.new(@fb.y_plane.size, 128_u8)
      @src_u = Bytes.new(@fb.u_plane.size, 128_u8)
      @src_v = Bytes.new(@fb.v_plane.size, 128_u8)

      @above_part = Array(UInt8).new(@mi_cols, 0_u8)
      @left_part = Array(UInt8).new(@mi_rows, 0_u8)
      @above_skip = Array(UInt8).new(@mi_cols, 0_u8)
      @left_skip = Array(UInt8).new(@mi_rows, 0_u8)
      @above_ymode = Array(UInt8).new(@mi_cols, DC_PRED.to_u8)
      @left_ymode = Array(UInt8).new(@mi_rows, DC_PRED.to_u8)

      @above_level = StaticArray[
        Array(UInt8).new(@mi_cols, 0_u8),
        Array(UInt8).new((@mi_cols + 1) >> 1, 0_u8),
        Array(UInt8).new((@mi_cols + 1) >> 1, 0_u8),
      ]
      @left_level = StaticArray[
        Array(UInt8).new(@mi_rows, 0_u8),
        Array(UInt8).new((@mi_rows + 1) >> 1, 0_u8),
        Array(UInt8).new((@mi_rows + 1) >> 1, 0_u8),
      ]
      @above_dc = StaticArray[
        Array(Int8).new(@mi_cols, 0_i8),
        Array(Int8).new((@mi_cols + 1) >> 1, 0_i8),
        Array(Int8).new((@mi_cols + 1) >> 1, 0_i8),
      ]
      @left_dc = StaticArray[
        Array(Int8).new(@mi_rows, 0_i8),
        Array(Int8).new((@mi_rows + 1) >> 1, 0_i8),
        Array(Int8).new((@mi_rows + 1) >> 1, 0_i8),
      ]

      @y_qcoeffs = Slice(Int32).new(64, 0)
      @u_qcoeffs = Slice(Int32).new(16, 0)
      @v_qcoeffs = Slice(Int32).new(16, 0)
      @dq_coeffs = Slice(Int32).new(64, 0)
      @tx_tmp = Slice(Int32).new(64, 0)
      @fdct_buf = Slice(Int32).new(64, 0)
      @levels = Slice(UInt8).new(12 * 12, 0_u8)
    end

    def encode_frame(frame : Kino::Video::Frame) : Array(EncodedSample)
      raise Error.new("AV1 SoftwareEncoder is closed") if @closed
      if frame.width != @width || frame.height != @height
        raise Error.new("Frame dimensions #{frame.width}x#{frame.height} do not match encoder dimensions #{@width}x#{@height}")
      end

      load_source_planes!(frame)
      tile_bytes = encode_tile

      # Combine uncompressed frame header + 1x1 tile payload into OBU_FRAME
      frame_payload = Bytes.new(@frame_header_bytes.size + tile_bytes.size)
      frame_payload[0, @frame_header_bytes.size].copy_from(@frame_header_bytes)
      frame_payload[@frame_header_bytes.size, tile_bytes.size].copy_from(tile_bytes)
      frame_obu = OBU.build(OBUType::Frame, frame_payload, has_size_field: true)

      # Assemble temporal unit: OBU_SEQUENCE_HEADER + OBU_FRAME
      tu = Bytes.new(@seq_header_obu.size + frame_obu.size)
      tu[0, @seq_header_obu.size].copy_from(@seq_header_obu)
      tu[@seq_header_obu.size, frame_obu.size].copy_from(frame_obu)

      [EncodedSample.new(tu, true)]
    end

    def close : Nil
      @closed = true
    end

    # --- Header Serialization ---

    private def compute_level_idx : Int32
      pixels = @width.to_i64 * @height.to_i64
      if pixels <= 147_456_i64
        0 # 2.0
      elsif pixels <= 278_784_i64
        1 # 2.1
      elsif pixels <= 665_856_i64
        4 # 3.0
      elsif pixels <= 1_065_024_i64
        5 # 3.1
      elsif pixels <= 2_359_296_i64
        8 # 4.0
      else
        12 # 5.0
      end
    end

    private def build_sequence_header_obu : Bytes
      bw = BitWriter.new
      level_idx = compute_level_idx

      bw.write_bits(0, 3)         # seq_profile = 0 (Main, 8-bit 4:2:0)
      bw.write_bool(false)        # still_picture = 0
      bw.write_bool(false)        # reduced_still_picture_header = 0
      bw.write_bool(false)        # timing_info_present_flag = 0
      bw.write_bool(false)        # initial_display_delay_present_flag = 0
      bw.write_bits(0, 5)         # operating_points_cnt_minus_1 = 0
      bw.write_bits(0, 12)        # operating_point_idc[0] = 0
      bw.write_bits(level_idx, 5) # seq_level_idx[0]
      bw.write_bits(0, 1) if level_idx > 7

      w_bits = Math.max(1, (@width - 1).bit_length)
      h_bits = Math.max(1, (@height - 1).bit_length)
      bw.write_bits(w_bits - 1, 4)
      bw.write_bits(h_bits - 1, 4)
      bw.write_bits(@width - 1, w_bits)
      bw.write_bits(@height - 1, h_bits)

      bw.write_bool(false) # frame_id_numbers_present_flag = 0
      bw.write_bool(false) # use_128x128_superblock = 0 (64x64)
      bw.write_bool(false) # enable_filter_intra = 0
      bw.write_bool(false) # enable_intra_edge_filter = 0
      bw.write_bool(false) # enable_interintra_compound = 0
      bw.write_bool(false) # enable_masked_compound = 0
      bw.write_bool(false) # enable_warped_motion = 0
      bw.write_bool(false) # enable_dual_filter = 0
      bw.write_bool(false) # enable_order_hint = 0
      # seq_choose_screen_content_tools = 0, seq_force_screen_content_tools = 0
      bw.write_bool(false)
      bw.write_bits(0, 1)
      bw.write_bool(false) # enable_superres = 0
      bw.write_bool(false) # enable_cdef = 0
      bw.write_bool(false) # enable_restoration = 0

      # color_config(): 8-bit 4:2:0 BT.709 limited range
      bw.write_bool(false) # high_bitdepth = 0
      bw.write_bool(false) # mono_chrome = 0
      bw.write_bool(true)  # color_description_present_flag = 1
      bw.write_bits(1, 8)  # color_primaries = BT.709
      bw.write_bits(1, 8)  # transfer_characteristics = BT.709
      bw.write_bits(1, 8)  # matrix_coefficients = BT.709
      bw.write_bool(false) # color_range = 0 (limited)
      bw.write_bits(0, 2)  # chroma_sample_position = CSP_UNKNOWN
      bw.write_bool(false) # separate_uv_delta_q = 0

      bw.write_bool(false) # film_grain_params_present = 0
      bw.trailing_bits

      OBU.build(OBUType::SequenceHeader, bw.to_bytes, has_size_field: true)
    end

    private def build_frame_header_bytes : Bytes
      bw = BitWriter.new

      bw.write_bool(false) # show_existing_frame = 0
      bw.write_bits(0, 2)  # frame_type = KEY_FRAME (0)
      bw.write_bool(true)  # show_frame = 1
      # error_resilient_mode is implicitly 1 for KEY_FRAME && show_frame
      bw.write_bool(true)  # disable_cdf_update = 1 (also forces disable_frame_end_update_cdf = 1)
      bw.write_bool(false) # frame_size_override_flag = 0
      # frame_size(): 0 bits; render_size():
      bw.write_bool(false) # render_and_frame_size_different = 0

      # tile_info(): 1x1 uniform tile
      max_tile_width_sb = MAX_TILE_WIDTH >> 6 # 64
      max_tile_area_sb = MAX_TILE_AREA >> 12  # 2304
      min_log2_tile_cols = Constants.tile_log2(max_tile_width_sb, @sb_cols)
      max_log2_tile_cols = Constants.tile_log2(1, Math.min(@sb_cols, MAX_TILE_COLS))
      max_log2_tile_rows = Constants.tile_log2(1, Math.min(@sb_rows, MAX_TILE_ROWS))
      min_log2_tiles = Math.max(min_log2_tile_cols, Constants.tile_log2(max_tile_area_sb, @sb_rows * @sb_cols))
      min_log2_tile_rows = Math.max(min_log2_tiles - min_log2_tile_cols, 0)

      bw.write_bool(true) # uniform_tile_spacing_flag = 1
      bw.write_bool(false) if min_log2_tile_cols < max_log2_tile_cols
      bw.write_bool(false) if min_log2_tile_rows < max_log2_tile_rows

      # quantization_params()
      bw.write_bits(@qindex, 8) # base_q_idx
      bw.write_bool(false)      # delta_q_y_dc = 0
      bw.write_bool(false)      # delta_q_u_dc = 0
      bw.write_bool(false)      # delta_q_u_ac = 0
      bw.write_bool(false)      # using_qmatrix = 0

      # segmentation_params()
      bw.write_bool(false) # segmentation_enabled = 0

      # delta_q_params()
      bw.write_bool(false) if @qindex > 0 # delta_q_present = 0

      unless @lossless
        # loop_filter_params()
        bw.write_bits(0, 6)  # loop_filter_level[0] = 0
        bw.write_bits(0, 6)  # loop_filter_level[1] = 0
        bw.write_bits(0, 3)  # loop_filter_sharpness = 0
        bw.write_bool(false) # loop_filter_delta_enabled = 0

        # tx_mode()
        bw.write_bool(false) # tx_mode_select = 0 => TX_MODE_LARGEST
      end

      # reduced_tx_set = 1 (TX_SET_INTRA_2 for luma)
      bw.write_bool(true)

      bw.byte_align
      bw.to_bytes
    end

    # --- Input Plane Conversion & Edge Padding ---

    private def load_source_planes!(frame : Kino::Video::Frame) : Nil
      y_stride = @fb.y_stride
      uv_stride = @fb.uv_stride
      alloc_h = @src_y.size // y_stride
      alloc_uv_h = @src_u.size // uv_stride

      case frame.pixel_format
      in .i420?
        copy_and_pad_plane(frame.planes[0], frame.strides[0], @src_y, y_stride, @width, @height, alloc_h)
        copy_and_pad_plane(frame.planes[1], frame.strides[1], @src_u, uv_stride, @uv_width, @uv_height, alloc_uv_h)
        copy_and_pad_plane(frame.planes[2], frame.strides[2], @src_v, uv_stride, @uv_width, @uv_height, alloc_uv_h)
      in .nv12?
        copy_and_pad_plane(frame.planes[0], frame.strides[0], @src_y, y_stride, @width, @height, alloc_h)
        deinterleave_and_pad_nv12(frame.planes[1], frame.strides[1], @src_u, @src_v, uv_stride, @uv_width, @uv_height, alloc_uv_h)
      in .rgba8?
        rgba_to_padded_i420_bt709(frame.planes[0], frame.strides[0], y_stride, uv_stride, alloc_h, alloc_uv_h)
      end
    end

    private def copy_and_pad_plane(
      src : Bytes,
      src_stride : Int32,
      dst : Bytes,
      dst_stride : Int32,
      w : Int32,
      h : Int32,
      alloc_h : Int32,
    ) : Nil
      h.times do |y|
        dst_off = y * dst_stride
        dst[dst_off, w].copy_from(src[y * src_stride, w])
        last = dst[dst_off + w - 1]
        (w...dst_stride).each { |x| dst[dst_off + x] = last }
      end
      last_row = dst[(h - 1) * dst_stride, dst_stride]
      (h...alloc_h).each do |y|
        dst[y * dst_stride, dst_stride].copy_from(last_row)
      end
    end

    private def deinterleave_and_pad_nv12(
      uv_src : Bytes,
      uv_src_stride : Int32,
      u_dst : Bytes,
      v_dst : Bytes,
      dst_stride : Int32,
      uv_w : Int32,
      uv_h : Int32,
      alloc_uv_h : Int32,
    ) : Nil
      uv_h.times do |y|
        src_off = y * uv_src_stride
        dst_off = y * dst_stride
        uv_w.times do |x|
          u_dst[dst_off + x] = uv_src[src_off + x * 2]
          v_dst[dst_off + x] = uv_src[src_off + x * 2 + 1]
        end
        last_u = u_dst[dst_off + uv_w - 1]
        last_v = v_dst[dst_off + uv_w - 1]
        (uv_w...dst_stride).each do |x|
          u_dst[dst_off + x] = last_u
          v_dst[dst_off + x] = last_v
        end
      end
      last_u_row = u_dst[(uv_h - 1) * dst_stride, dst_stride]
      last_v_row = v_dst[(uv_h - 1) * dst_stride, dst_stride]
      (uv_h...alloc_uv_h).each do |y|
        u_dst[y * dst_stride, dst_stride].copy_from(last_u_row)
        v_dst[y * dst_stride, dst_stride].copy_from(last_v_row)
      end
    end

    # Converts RGBA8 to limited-range BT.709 I420 with 2x2 box-averaged chroma and edge padding.
    private def rgba_to_padded_i420_bt709(
      rgba : Bytes,
      rgba_stride : Int32,
      y_stride : Int32,
      uv_stride : Int32,
      alloc_h : Int32,
      alloc_uv_h : Int32,
    ) : Nil
      src_ptr = rgba.to_unsafe
      y_ptr = @src_y.to_unsafe
      u_ptr = @src_u.to_unsafe
      v_ptr = @src_v.to_unsafe

      @height.times do |row|
        srow = src_ptr + row * rgba_stride
        yrow = y_ptr + row * y_stride
        @width.times do |col|
          p = srow + col * 4
          r = p[0].to_i32
          g = p[1].to_i32
          b = p[2].to_i32
          yv = ((11966 * r + 40254 * g + 4064 * b + 32768) >> 16) + 16
          yrow[col] = Constants.clamp(yv, 0, 255).to_u8
        end
        last_y = yrow[@width - 1]
        (@width...y_stride).each { |col| yrow[col] = last_y }
      end
      last_y_row = @src_y[(@height - 1) * y_stride, y_stride]
      (@height...alloc_h).each do |row|
        @src_y[row * y_stride, y_stride].copy_from(last_y_row)
      end

      @uv_height.times do |cy|
        y0 = cy * 2
        y1 = y0 + 1 < @height ? y0 + 1 : y0
        srow0 = src_ptr + y0 * rgba_stride
        srow1 = src_ptr + y1 * rgba_stride
        urow = u_ptr + cy * uv_stride
        vrow = v_ptr + cy * uv_stride
        @uv_width.times do |cx|
          x0 = cx * 2
          x1 = x0 + 1 < @width ? x0 + 1 : x0
          p00 = srow0 + x0 * 4
          p01 = srow0 + x1 * 4
          p10 = srow1 + x0 * 4
          p11 = srow1 + x1 * 4
          r = (p00[0].to_i32 + p01[0].to_i32 + p10[0].to_i32 + p11[0].to_i32 + 2) >> 2
          g = (p00[1].to_i32 + p01[1].to_i32 + p10[1].to_i32 + p11[1].to_i32 + 2) >> 2
          b = (p00[2].to_i32 + p01[2].to_i32 + p10[2].to_i32 + p11[2].to_i32 + 2) >> 2
          uv = ((-6596 * r - 22189 * g + 28785 * b + 32768) >> 16) + 128
          vv = ((28785 * r - 26146 * g - 2639 * b + 32768) >> 16) + 128
          urow[cx] = Constants.clamp(uv, 0, 255).to_u8
          vrow[cx] = Constants.clamp(vv, 0, 255).to_u8
        end
        last_u = urow[@uv_width - 1]
        last_v = vrow[@uv_width - 1]
        (@uv_width...uv_stride).each do |cx|
          urow[cx] = last_u
          vrow[cx] = last_v
        end
      end
      last_u_row = @src_u[(@uv_height - 1) * uv_stride, uv_stride]
      last_v_row = @src_v[(@uv_height - 1) * uv_stride, uv_stride]
      (@uv_height...alloc_uv_h).each do |cy|
        @src_u[cy * uv_stride, uv_stride].copy_from(last_u_row)
        @src_v[cy * uv_stride, uv_stride].copy_from(last_v_row)
      end
    end

    # --- Tile Encoding ---

    private def encode_tile : Bytes
      @ec.reset(disable_cdf_update: true)
      @above_part.fill(0_u8)
      @above_skip.fill(0_u8)
      @above_ymode.fill(DC_PRED.to_u8)
      3.times do |p|
        @above_level[p].fill(0_u8)
        @above_dc[p].fill(0_i8)
      end

      r = 0
      while r < @mi_rows
        @left_part.fill(0_u8)
        @left_skip.fill(0_u8)
        @left_ymode.fill(DC_PRED.to_u8)
        3.times do |p|
          @left_level[p].fill(0_u8)
          @left_dc[p].fill(0_i8)
        end

        c = 0
        while c < @mi_cols
          encode_partition(r, c, BLOCK_64X64)
          c += 16
        end
        r += 16
      end

      @ec.finish
    end

    private def encode_partition(r : Int32, c : Int32, bsize : Int32) : Nil
      return if r >= @mi_rows || c >= @mi_cols

      bsl = MI_WIDTH_LOG2[bsize] # 4 (64), 3 (32), 2 (16), 1 (8)
      half = 1 << (bsl - 1)
      has_rows = (r + half) < @mi_rows
      has_cols = (c + half) < @mi_cols

      bl = 5 - bsl
      avail_u = r > 0
      avail_l = c > 0
      above_ctx = (avail_u && @above_part[c].to_i32 < bsl) ? 1 : 0
      left_ctx = (avail_l && @left_part[r].to_i32 < bsl) ? 1 : 0
      ctx = left_ctx * 2 + above_ctx
      pcdf = @cdf.partition(bl, ctx)

      if bsize == BLOCK_8X8
        # mi_rows and mi_cols are always even, so has_rows && has_cols is always true for 8x8
        @ec.write_symbol(PARTITION_NONE, pcdf, 3)
        encode_block_8x8(r, c)
        return
      end

      # Split 64x64 -> 32x32 -> 16x16 -> 8x8
      if has_rows && has_cols
        @ec.write_symbol(PARTITION_SPLIT, pcdf, 9)
      elsif has_cols
        psum = gather_split_or_horz_prob(pcdf, bsize)
        @ec.write_bool_prob(1, psum)
      elsif has_rows
        psum = gather_split_or_vert_prob(pcdf, bsize)
        @ec.write_bool_prob(1, psum)
      end
      # When !has_rows && !has_cols, PARTITION_SPLIT is implicit (0 symbols).

      sub = SUBSIZE_SPLIT[bsize]
      encode_partition(r, c, sub)
      encode_partition(r, c + half, sub)
      encode_partition(r + half, c, sub)
      encode_partition(r + half, c + half, sub)
    end

    private def gather_split_or_horz_prob(icdf : Slice(UInt16), bsize : Int32) : UInt32
      if bsize == BLOCK_8X8
        icdf[PARTITION_VERT - 1].to_u32 - icdf[PARTITION_VERT].to_u32 + icdf[PARTITION_SPLIT - 1].to_u32
      else
        out = icdf[PARTITION_VERT - 1].to_u32 - icdf[PARTITION_HORZ_A].to_u32
        out += icdf[PARTITION_VERT_A - 1].to_u32
        if bsize != BLOCK_128X128
          out = (out.to_i32 + icdf[PARTITION_VERT_4 - 1].to_i32 - icdf[PARTITION_VERT_B].to_i32).to_u32
        end
        out
      end
    end

    private def gather_split_or_vert_prob(icdf : Slice(UInt16), bsize : Int32) : UInt32
      if bsize == BLOCK_8X8
        icdf[PARTITION_HORZ - 1].to_u32 - icdf[PARTITION_HORZ].to_u32 + icdf[PARTITION_SPLIT - 1].to_u32
      else
        out = icdf[PARTITION_HORZ - 1].to_u32 - icdf[PARTITION_HORZ].to_u32
        out += icdf[PARTITION_SPLIT - 1].to_u32 - icdf[PARTITION_VERT_A].to_u32
        if bsize != BLOCK_128X128
          out += icdf[PARTITION_HORZ_4 - 1].to_u32 - icdf[PARTITION_HORZ_4].to_u32
        end
        out
      end
    end

    private def encode_block_8x8(r : Int32, c : Int32) : Nil
      avail_u = r > 0
      avail_l = c > 0

      px = c * 4
      py = r * 4
      cx = px >> 1
      cy = py >> 1

      y_stride = @fb.y_stride
      uv_stride = @fb.uv_stride
      y_dst = @fb.y_plane.to_unsafe + py * y_stride + px
      y_src = @src_y.to_unsafe + py * y_stride + px
      u_dst = @fb.u_plane.to_unsafe + cy * uv_stride + cx
      u_src = @src_u.to_unsafe + cy * uv_stride + cx
      v_dst = @fb.v_plane.to_unsafe + cy * uv_stride + cx
      v_src = @src_v.to_unsafe + cy * uv_stride + cx

      dc_q = DC_QLOOKUP_8[@qindex]
      ac_q = AC_QLOOKUP_8[@qindex]

      # 1. Pick best Y intra mode (evaluated directly via IntraPred on reconstructed neighbors)
      y_mode = select_best_luma_mode(y_dst, y_src, y_stride, px, py, avail_u, avail_l)
      uv_mode = DC_PRED

      # 2. Predict, forward transform, quantize, and in-loop reconstruct Y, U, V
      y_any_nz = false
      y_eobs = StaticArray[0, 0, 0, 0]

      if @lossless
        # 4x4 WHT across 4 subblocks in raster order
        4.times do |sb|
          bx = (sb & 1) * 4
          by = (sb >> 1) * 4
          sub_dst = y_dst + by * y_stride + bx
          sub_src = y_src + by * y_stride + bx
          sub_px = px + bx
          sub_py = py + by

          IntraPred.predict(
            sub_dst, y_stride, sub_px, sub_py, 4, 4,
            y_mode, 0, sub_py > 0, sub_px > 0, false, false,
            @width, @height, false,
          )

          qptr = @y_qcoeffs.to_unsafe + sb * 16
          eob = forward_wht4_block(sub_src, sub_dst, y_stride, qptr)
          y_eobs[sb] = eob
          if eob > 0
            y_any_nz = true
            16.times { |i| @dq_coeffs[i] = qptr[i] << 2 }
            Transforms.inverse_transform_add(@dq_coeffs.to_unsafe, TX_4X4, DCT_DCT, true, sub_dst, y_stride, @tx_tmp.to_unsafe)
          end
        end
      else
        # Single 8x8 DCT on luma
        IntraPred.predict(
          y_dst, y_stride, px, py, 8, 8,
          y_mode, 0, avail_u, avail_l, false, false,
          @width, @height, false,
        )
        y_eob = forward_dct8_quant(y_src, y_dst, y_stride, dc_q, ac_q, @y_qcoeffs.to_unsafe)
        y_eobs[0] = y_eob
        if y_eob > 0
          y_any_nz = true
          dequantize_block(@y_qcoeffs.to_unsafe, @dq_coeffs.to_unsafe, 64, dc_q, ac_q)
          Transforms.inverse_transform_add(@dq_coeffs.to_unsafe, TX_8X8, DCT_DCT, false, y_dst, y_stride, @tx_tmp.to_unsafe)
        end
      end

      # Chroma U (4x4)
      IntraPred.predict(
        u_dst, uv_stride, cx, cy, 4, 4,
        uv_mode, 0, cy > 0, cx > 0, false, false,
        @uv_width, @uv_height, false,
      )
      u_eob = if @lossless
                forward_wht4_block(u_src, u_dst, uv_stride, @u_qcoeffs.to_unsafe)
              else
                forward_dct4_quant(u_src, u_dst, uv_stride, dc_q, ac_q, @u_qcoeffs.to_unsafe)
              end
      if u_eob > 0
        if @lossless
          16.times { |i| @dq_coeffs[i] = @u_qcoeffs[i] << 2 }
        else
          dequantize_block(@u_qcoeffs.to_unsafe, @dq_coeffs.to_unsafe, 16, dc_q, ac_q)
        end
        Transforms.inverse_transform_add(@dq_coeffs.to_unsafe, TX_4X4, DCT_DCT, @lossless, u_dst, uv_stride, @tx_tmp.to_unsafe)
      end

      # Chroma V (4x4)
      IntraPred.predict(
        v_dst, uv_stride, cx, cy, 4, 4,
        uv_mode, 0, cy > 0, cx > 0, false, false,
        @uv_width, @uv_height, false,
      )
      v_eob = if @lossless
                forward_wht4_block(v_src, v_dst, uv_stride, @v_qcoeffs.to_unsafe)
              else
                forward_dct4_quant(v_src, v_dst, uv_stride, dc_q, ac_q, @v_qcoeffs.to_unsafe)
              end
      if v_eob > 0
        if @lossless
          16.times { |i| @dq_coeffs[i] = @v_qcoeffs[i] << 2 }
        else
          dequantize_block(@v_qcoeffs.to_unsafe, @dq_coeffs.to_unsafe, 16, dc_q, ac_q)
        end
        Transforms.inverse_transform_add(@dq_coeffs.to_unsafe, TX_4X4, DCT_DCT, @lossless, v_dst, uv_stride, @tx_tmp.to_unsafe)
      end

      skip = !y_any_nz && u_eob == 0 && v_eob == 0

      # 3. Emit block header symbols in exact TileDecoder order
      skip_ctx = (avail_u ? @above_skip[c].to_i32 : 0) + (avail_l ? @left_skip[r].to_i32 : 0)
      @ec.write_bool_adapt(skip ? 1 : 0, @cdf.skip(skip_ctx))

      above_mode = avail_u ? @above_ymode[c].to_i32 : DC_PRED
      left_mode = avail_l ? @left_ymode[r].to_i32 : DC_PRED
      @ec.write_symbol(
        y_mode,
        @cdf.kf_y_mode(TileDecoder::INTRA_MODE_CTX[above_mode], TileDecoder::INTRA_MODE_CTX[left_mode]),
        12,
      )

      # For BLOCK_8X8, MI_WIDTH_LOG2 + MI_HEIGHT_LOG2 == 2 >= 2, so directional modes code angle_delta
      if y_mode >= V_PRED && y_mode <= D67_PRED
        @ec.write_symbol(3, @cdf.angle_delta(y_mode - 1), 6) # angle_delta = 0
      end

      # UV mode (cfl_allowed = 1 for BLOCK_8X8)
      @ec.write_symbol(uv_mode, @cdf.uv_mode(1, y_mode), 13)

      # 4. Emit coefficients & update level/DC contexts
      ctr = r >> 1
      ctc = c >> 1

      if skip
        2.times do |i|
          @above_level[0][c + i] = 0_u8
          @above_dc[0][c + i] = 0_i8
          @left_level[0][r + i] = 0_u8
          @left_dc[0][r + i] = 0_i8
        end
        @above_level[1][ctc] = 0_u8
        @above_dc[1][ctc] = 0_i8
        @left_level[1][ctr] = 0_u8
        @left_dc[1][ctr] = 0_i8
        @above_level[2][ctc] = 0_u8
        @above_dc[2][ctc] = 0_i8
        @left_level[2][ctr] = 0_u8
        @left_dc[2][ctr] = 0_i8
      else
        if @lossless
          4.times do |sb|
            bx4 = sb & 1
            by4 = sb >> 1
            tc_sub = c + bx4
            tr_sub = r + by4
            a_lvl = @above_level[0][tc_sub].to_i32
            a_dc = @above_dc[0][tc_sub].to_i32
            l_lvl = @left_level[0][tr_sub].to_i32
            l_dc = @left_dc[0][tr_sub].to_i32

            cul, dc_cat = encode_txb(
              0, TX_4X4, BLOCK_8X8, y_mode, y_eobs[sb],
              a_lvl, l_lvl, a_dc, l_dc, @y_qcoeffs.to_unsafe + sb * 16,
            )
            dc_ctx_v = dc_cat == 1 ? -1_i8 : (dc_cat == 2 ? 1_i8 : 0_i8)
            @above_level[0][tc_sub] = cul.to_u8
            @above_dc[0][tc_sub] = dc_ctx_v
            @left_level[0][tr_sub] = cul.to_u8
            @left_dc[0][tr_sub] = dc_ctx_v
          end
        else
          a_lvl = @above_level[0][c].to_i32 | @above_level[0][c + 1].to_i32
          a_dc = @above_dc[0][c].to_i32 + @above_dc[0][c + 1].to_i32
          l_lvl = @left_level[0][r].to_i32 | @left_level[0][r + 1].to_i32
          l_dc = @left_dc[0][r].to_i32 + @left_dc[0][r + 1].to_i32

          cul, dc_cat = encode_txb(
            0, TX_8X8, BLOCK_8X8, y_mode, y_eobs[0],
            a_lvl, l_lvl, a_dc, l_dc, @y_qcoeffs.to_unsafe,
          )
          dc_ctx_v = dc_cat == 1 ? -1_i8 : (dc_cat == 2 ? 1_i8 : 0_i8)
          2.times do |i|
            @above_level[0][c + i] = cul.to_u8
            @above_dc[0][c + i] = dc_ctx_v
            @left_level[0][r + i] = cul.to_u8
            @left_dc[0][r + i] = dc_ctx_v
          end
        end

        # U plane
        cul_u, dc_u = encode_txb(
          1, TX_4X4, BLOCK_4X4, uv_mode, u_eob,
          @above_level[1][ctc].to_i32, @left_level[1][ctr].to_i32,
          @above_dc[1][ctc].to_i32, @left_dc[1][ctr].to_i32,
          @u_qcoeffs.to_unsafe,
        )
        dc_u_v = dc_u == 1 ? -1_i8 : (dc_u == 2 ? 1_i8 : 0_i8)
        @above_level[1][ctc] = cul_u.to_u8
        @above_dc[1][ctc] = dc_u_v
        @left_level[1][ctr] = cul_u.to_u8
        @left_dc[1][ctr] = dc_u_v

        # V plane
        cul_v, dc_v = encode_txb(
          2, TX_4X4, BLOCK_4X4, uv_mode, v_eob,
          @above_level[2][ctc].to_i32, @left_level[2][ctr].to_i32,
          @above_dc[2][ctc].to_i32, @left_dc[2][ctr].to_i32,
          @v_qcoeffs.to_unsafe,
        )
        dc_v_v = dc_v == 1 ? -1_i8 : (dc_v == 2 ? 1_i8 : 0_i8)
        @above_level[2][ctc] = cul_v.to_u8
        @above_dc[2][ctc] = dc_v_v
        @left_level[2][ctr] = cul_v.to_u8
        @left_dc[2][ctr] = dc_v_v
      end

      # 5. Update block neighbor contexts
      skip_u8 = skip ? 1_u8 : 0_u8
      ym_u8 = y_mode.to_u8
      2.times do |i|
        @above_skip[c + i] = skip_u8
        @left_skip[r + i] = skip_u8
        @above_ymode[c + i] = ym_u8
        @left_ymode[r + i] = ym_u8
        @above_part[c + i] = 1_u8 # MI_WIDTH_LOG2[BLOCK_8X8]
        @left_part[r + i] = 1_u8  # MI_HEIGHT_LOG2[BLOCK_8X8]
      end
    end

    private def select_best_luma_mode(
      dst : Pointer(UInt8),
      src : Pointer(UInt8),
      stride : Int32,
      px : Int32,
      py : Int32,
      avail_u : Bool,
      avail_l : Bool,
    ) : Int32
      best_mode = DC_PRED
      best_cost = Int64::MAX

      LUMA_CANDIDATE_MODES.each do |mode|
        IntraPred.predict(
          dst, stride, px, py, 8, 8,
          mode, 0, avail_u, avail_l, false, false,
          @width, @height, false,
        )

        sse = 0_i64
        8.times do |y|
          srow = src + y * stride
          drow = dst + y * stride
          8.times do |x|
            d = srow[x].to_i32 - drow[x].to_i32
            sse += (d * d).to_i64
          end
        end

        # Small bias favoring DC_PRED / non-angle modes on near-ties
        cost = sse + (mode == DC_PRED ? 0_i64 : (mode == V_PRED || mode == H_PRED ? 64_i64 : 32_i64))
        if cost < best_cost
          best_cost = cost
          best_mode = mode
        end
      end

      best_mode
    end

    # --- Coefficient Symbol Coding (Exact Inverse of CoeffDecoder.decode_coeffs) ---

    private def encode_txb(
      plane : Int32,
      tx_size : Int32,
      bsize : Int32,
      y_mode : Int32,
      eob : Int32,
      above_ctx : Int32,
      left_ctx : Int32,
      above_dc_sign : Int32,
      left_dc_sign : Int32,
      qcoeffs : Pointer(Int32),
    ) : {Int32, Int32}
      ptype = plane > 0 ? 1 : 0
      sw = TX_WIDTH[tx_size]
      sh = TX_HEIGHT[tx_size]
      txs_ctx = CoeffDecoder::TXS_CTX[tx_size]

      # 1. txb_skip (all_zero)
      skip_ctx = CoeffDecoder.get_txb_skip_context(tx_size, bsize, plane, above_ctx, left_ctx)
      if eob == 0
        @ec.write_bool_adapt(1, @cdf.coef_skip(txs_ctx, skip_ctx))
        return {0, 0}
      end
      @ec.write_bool_adapt(0, @cdf.coef_skip(txs_ctx, skip_ctx))

      # 2. tx_type (luma only, when !lossless; symbol 1 = DCT_DCT in TXTP_INTRA2)
      if plane == 0 && !@lossless
        tx_sz_sqr = TX_SIZE_SQR[tx_size]
        @ec.write_symbol(1, @cdf.txtp_intra2(tx_sz_sqr, y_mode), 4)
      end

      # 3. EOB
      eob_pt = eob == 1 ? 1 : ((eob - 1).bit_length + 1)
      if sw * sh == 16
        @ec.write_symbol(eob_pt - 1, @cdf.eob_bin_16(ptype, 0), 4)
      else
        @ec.write_symbol(eob_pt - 1, @cdf.eob_bin_64(ptype, 0), 6)
      end

      if eob_pt >= 3
        extra_bits = eob_pt - 2
        rem = eob - ((1 << extra_bits) + 1)
        hi = (rem >> (extra_bits - 1)) & 1
        @ec.write_bool_adapt(hi, @cdf.eob_hi_bit(txs_ctx, ptype, eob_pt - 3))
        (extra_bits - 2).downto(0) do |b|
          @ec.write_bool((rem >> b) & 1)
        end
      end

      # 4. Reverse scan: coeff_base_eob, coeff_base, coeff_br
      scan = CoeffDecoder::SCAN_2D[tx_size]
      lstride = sw + 4
      levels_ptr = @levels.to_unsafe
      ((sh + 4) * lstride).times { |i| levels_ptr[i] = 0_u8 }

      # c = eob - 1 (coeff_base_eob)
      c = eob - 1
      pos = scan[c].to_i32
      row = pos // sw
      col = pos % sw
      abs_lv = qcoeffs[pos].abs
      base_lv = abs_lv > 3 ? 3 : abs_lv
      eob_base_ctx = CoeffDecoder.get_eob_base_context(c, sw * sh)
      @ec.write_symbol(base_lv - 1, @cdf.eob_base_tok(txs_ctx, ptype, eob_base_ctx), 2)
      coded_lv = base_lv
      if base_lv > 2
        br_ctx = CoeffDecoder.get_br_context(levels_ptr, lstride, row, col, CoeffDecoder::TX_CLASS_2D)
        br_rem = abs_lv - 3
        br_rem = 12 if br_rem > 12
        write_br(txs_ctx, ptype, br_ctx, br_rem)
        coded_lv = 3 + br_rem
      end
      levels_ptr[row * lstride + col] = coded_lv.to_u8

      # Remaining c = eob - 2 down to 0
      c -= 1
      while c >= 0
        pos = scan[c].to_i32
        row = pos // sw
        col = pos % sw
        abs_lv = qcoeffs[pos].abs
        base_lv = abs_lv > 3 ? 3 : abs_lv
        base_ctx = CoeffDecoder.get_base_context(levels_ptr, lstride, row, col, CoeffDecoder::TX_CLASS_2D, 0)
        @ec.write_symbol(base_lv, @cdf.base_tok_2d(txs_ctx, ptype, base_ctx), 3)
        coded_lv = base_lv
        if base_lv > 2
          br_ctx = CoeffDecoder.get_br_context(levels_ptr, lstride, row, col, CoeffDecoder::TX_CLASS_2D)
          br_rem = abs_lv - 3
          br_rem = 12 if br_rem > 12
          write_br(txs_ctx, ptype, br_ctx, br_rem)
          coded_lv = 3 + br_rem
        end
        levels_ptr[row * lstride + col] = coded_lv.to_u8
        c -= 1
      end

      # 5. Forward scan: signs + Golomb
      cul_level = 0
      dc_category = 0
      eob.times do |idx|
        pos = scan[idx].to_i32
        lv_signed = qcoeffs[pos]
        next if lv_signed == 0

        sign = lv_signed < 0 ? 1 : 0
        abs_lv = lv_signed.abs

        if pos == 0
          dc_ctx = CoeffDecoder.get_dc_sign_context(above_dc_sign, left_dc_sign)
          @ec.write_bool_adapt(sign, @cdf.dc_sign(ptype, dc_ctx))
          dc_category = sign != 0 ? 1 : 2
        else
          @ec.write_bool(sign)
        end

        if abs_lv > 14
          @ec.write_golomb(abs_lv - 15)
        end

        cul_level += abs_lv
      end

      cul_level = 63 if cul_level > 63
      {cul_level, dc_category}
    end

    @[AlwaysInline]
    private def write_br(txs_ctx : Int32, ptype : Int32, br_ctx : Int32, br_rem : Int32) : Nil
      br_cdf = @cdf.br_tok(txs_ctx, ptype, br_ctx)
      rem = br_rem
      4.times do
        k = rem >= 3 ? 3 : rem
        @ec.write_symbol(k, br_cdf, 3)
        rem -= k
        break if k < 3
      end
    end

    # --- Forward Transforms & Quantization ---

    # 1D Forward DCT4 (exact transpose of Transforms.idct4).
    @[AlwaysInline]
    private def fdct4_1d(t : Pointer(Int32), stride : Int32) : Nil
      x0 = t[0 * stride].to_i64
      x1 = t[1 * stride].to_i64
      x2 = t[2 * stride].to_i64
      x3 = t[3 * stride].to_i64

      a0 = x0 + x3
      a1 = x1 + x2
      a2 = x1 - x2
      a3 = x0 - x3

      t[0 * stride] = (((a0 + a1) * 2896_i64 + 2048_i64) >> 12).to_i32
      t[1 * stride] = ((a3 * 3784_i64 + a2 * 1567_i64 + 2048_i64) >> 12).to_i32
      t[2 * stride] = (((a0 - a1) * 2896_i64 + 2048_i64) >> 12).to_i32
      t[3 * stride] = ((a3 * 1567_i64 - a2 * 3784_i64 + 2048_i64) >> 12).to_i32
    end

    # 1D Forward DCT8 (exact transpose of Transforms.idct8).
    @[AlwaysInline]
    private def fdct8_1d(t : Pointer(Int32), stride : Int32) : Nil
      x0 = t[0 * stride].to_i64
      x1 = t[1 * stride].to_i64
      x2 = t[2 * stride].to_i64
      x3 = t[3 * stride].to_i64
      x4 = t[4 * stride].to_i64
      x5 = t[5 * stride].to_i64
      x6 = t[6 * stride].to_i64
      x7 = t[7 * stride].to_i64

      s0 = x0 + x7
      s1 = x1 + x6
      s2 = x2 + x5
      s3 = x3 + x4
      s4 = x3 - x4
      s5 = x2 - x5
      s6 = x1 - x6
      s7 = x0 - x7

      t5 = ((s6 - s5) * 2896_i64 + 2048_i64) >> 12
      t6 = ((s6 + s5) * 2896_i64 + 2048_i64) >> 12

      u0 = s0 + s3
      u3 = s0 - s3
      u1 = s1 + s2
      u2 = s1 - s2
      u4 = s4 + t5
      u5 = s4 - t5
      u7 = s7 + t6
      u6 = s7 - t6

      t[0 * stride] = (((u0 + u1) * 2896_i64 + 2048_i64) >> 12).to_i32
      t[4 * stride] = (((u0 - u1) * 2896_i64 + 2048_i64) >> 12).to_i32
      t[2 * stride] = ((u2 * 1567_i64 + u3 * 3784_i64 + 2048_i64) >> 12).to_i32
      t[6 * stride] = ((-u2 * 3784_i64 + u3 * 1567_i64 + 2048_i64) >> 12).to_i32
      t[1 * stride] = ((u4 * 799_i64 + u7 * 4017_i64 + 2048_i64) >> 12).to_i32
      t[7 * stride] = ((-u4 * 4017_i64 + u7 * 799_i64 + 2048_i64) >> 12).to_i32
      t[5 * stride] = ((u5 * 3406_i64 + u6 * 2276_i64 + 2048_i64) >> 12).to_i32
      t[3 * stride] = ((-u5 * 2276_i64 + u6 * 3406_i64 + 2048_i64) >> 12).to_i32
    end

    # 1D Forward WHT4 (exact bit-exact inverse of Transforms.iwht4).
    @[AlwaysInline]
    private def fwht4_1d(t : Pointer(Int32), stride : Int32) : Nil
      x0 = t[0 * stride]
      x1 = t[1 * stride]
      x2 = t[2 * stride]
      x3 = t[3 * stride]

      a1 = x0 + x1
      d1 = x3 - x2
      e = (a1 - d1) >> 1
      t3 = e - x1
      t1 = e - x2
      t0 = a1 - t1
      t2 = d1 + t3

      t[0 * stride] = t0
      t[1 * stride] = t1
      t[2 * stride] = t2
      t[3 * stride] = t3
    end

    # 2D Forward WHT4 on residual `src - pred` for lossless mode. Returns `eob`.
    private def forward_wht4_block(
      src : Pointer(UInt8),
      pred : Pointer(UInt8),
      stride : Int32,
      qcoeffs : Pointer(Int32),
    ) : Int32
      4.times do |y|
        srow = src + y * stride
        prow = pred + y * stride
        4.times do |x|
          qcoeffs[y * 4 + x] = srow[x].to_i32 - prow[x].to_i32
        end
      end

      # Inverse of (row iwht4 -> col iwht4) is (col fwht4 -> row fwht4)
      4.times { |x| fwht4_1d(qcoeffs + x, 4) }
      4.times { |y| fwht4_1d(qcoeffs + y * 4, 1) }

      scan = CoeffDecoder::SCAN_2D[TX_4X4]
      15.downto(0) do |idx|
        return idx + 1 if qcoeffs[scan[idx].to_i32] != 0
      end
      0
    end

    # 2D Forward DCT4 + quantization on residual `src - pred`. Returns `eob`.
    private def forward_dct4_quant(
      src : Pointer(UInt8),
      pred : Pointer(UInt8),
      stride : Int32,
      dc_q : Int32,
      ac_q : Int32,
      qcoeffs : Pointer(Int32),
    ) : Int32
      buf = @fdct_buf.to_unsafe
      4.times do |y|
        srow = src + y * stride
        prow = pred + y * stride
        4.times do |x|
          buf[y * 4 + x] = (srow[x].to_i32 - prow[x].to_i32) << 4
        end
      end

      4.times { |y| fdct4_1d(buf + y * 4, 1) }
      4.times { |x| fdct4_1d(buf + x, 4) }

      16.times do |i|
        c = Constants.round2_signed(buf[i], 2)
        q = i == 0 ? dc_q : ac_q
        qcoeffs[i] = quantize_coeff(c, q)
      end

      scan = CoeffDecoder::SCAN_2D[TX_4X4]
      15.downto(0) do |idx|
        return idx + 1 if qcoeffs[scan[idx].to_i32] != 0
      end
      0
    end

    # 2D Forward DCT8 + quantization on residual `src - pred`. Returns `eob`.
    private def forward_dct8_quant(
      src : Pointer(UInt8),
      pred : Pointer(UInt8),
      stride : Int32,
      dc_q : Int32,
      ac_q : Int32,
      qcoeffs : Pointer(Int32),
    ) : Int32
      buf = @fdct_buf.to_unsafe
      8.times do |y|
        srow = src + y * stride
        prow = pred + y * stride
        8.times do |x|
          buf[y * 8 + x] = (srow[x].to_i32 - prow[x].to_i32) << 2
        end
      end

      8.times { |y| fdct8_1d(buf + y * 8, 1) }
      64.times { |i| buf[i] = Constants.round2_signed(buf[i], 1) }
      8.times { |x| fdct8_1d(buf + x, 8) }

      64.times do |i|
        q = i == 0 ? dc_q : ac_q
        qcoeffs[i] = quantize_coeff(buf[i], q)
      end

      scan = CoeffDecoder::SCAN_2D[TX_8X8]
      63.downto(0) do |idx|
        return idx + 1 if qcoeffs[scan[idx].to_i32] != 0
      end
      0
    end

    @[AlwaysInline]
    private def quantize_coeff(coeff : Int32, q : Int32) : Int32
      if coeff >= 0
        (coeff + (q >> 1)) // q
      else
        -(((-coeff) + (q >> 1)) // q)
      end
    end

    @[AlwaysInline]
    private def dequantize_block(
      qcoeffs : Pointer(Int32),
      dqcoeffs : Pointer(Int32),
      count : Int32,
      dc_q : Int32,
      ac_q : Int32,
    ) : Nil
      dqcoeffs[0] = qcoeffs[0] * dc_q
      i = 1
      while i < count
        dqcoeffs[i] = qcoeffs[i] * ac_q
        i += 1
      end
    end
  end
end
