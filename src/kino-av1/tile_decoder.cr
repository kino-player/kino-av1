module Kino::AV1
  # Decodes AV1 tiles (superblock partitioning, block mode info, coefficients,
  # intra/inter prediction, and inverse transform reconstruction).
  class TileDecoder
    include Constants

    INTRA_MODE_CTX = StaticArray[0, 1, 2, 3, 4, 4, 4, 4, 3, 0, 1, 2, 0]

    # Palette block size context (0..6) for blocks 8x8..64x64 (AV1 Spec Section 5.11.46)
    PALETTE_BSIZE_CTX = StaticArray[
      -1, -1, -1, 0, 1, 1, 2, 3, 3, 4, 5, 5, 6, -1, -1, -1, -1, -1, 2, 2, 4, 4,
    ]

    # Maps bsize -> tx_size CDF table index (0..3) in CdfContext#txsz
    # AV1 Spec: TX_8X8 -> 0 (2 syms), TX_16X16 -> 1 (3 syms), TX_32X32 -> 2 (3 syms), TX_64X64 -> 3 (3 syms)
    TX_SIZE_DEPTH_CAT = StaticArray[
      0, 0, 0, 0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 3, 0, 0, 1, 1, 2, 2,
    ]

    @seq : SequenceHeader
    @fh : FullFrameHeader
    @fb : FrameBuffer
    @cdf : CdfContext
    @ec : SymbolDecoder
    @ref_frames : Array(FrameBuffer?)
    @mf : MvRefs::MotionField?

    # Tile boundaries in 4x4 MI units
    @mi_row_start : Int32
    @mi_row_end : Int32
    @mi_col_start : Int32
    @mi_col_end : Int32

    # Per-superblock state
    @current_q_index : Int32
    @delta_lf : StaticArray(Int32, 4) = StaticArray[0, 0, 0, 0]
    @read_deltas : Bool = false

    # Above & left context arrays (indexed by MI col / MI row within tile)
    @above_part : Array(UInt8) # mi_width_log2 of block above (0..5)
    @left_part : Array(UInt8)  # mi_height_log2 of block left (0..5)
    @above_tx : Array(UInt8)   # luma tx width log2 (0..4, i.e. tx_w_log2 - 2)
    @left_tx : Array(UInt8)    # luma tx height log2 (0..4)
    @above_skip : Array(UInt8)
    @left_skip : Array(UInt8)
    @above_ymode : Array(UInt8)
    @left_ymode : Array(UInt8)
    @above_pal_y : Array(UInt8)
    @left_pal_y : Array(UInt8)
    @above_pal_u : Array(UInt8)
    @left_pal_u : Array(UInt8)
    @above_pal_colors_y : Array(StaticArray(UInt8, 8))
    @left_pal_colors_y : Array(StaticArray(UInt8, 8))
    @above_pal_colors_u : Array(StaticArray(UInt8, 8))
    @left_pal_colors_u : Array(StaticArray(UInt8, 8))

    # Inter-frame neighbor contexts
    @above_intra : Array(UInt8)
    @left_intra : Array(UInt8)
    @above_skip_mode : Array(UInt8)
    @left_skip_mode : Array(UInt8)
    @above_comp : Array(UInt8)
    @left_comp : Array(UInt8)
    @above_ref0 : Array(Int8)
    @left_ref0 : Array(Int8)
    @above_ref1 : Array(Int8)
    @left_ref1 : Array(Int8)
    @above_filter : StaticArray(Array(UInt8), 2)
    @left_filter : StaticArray(Array(UInt8), 2)
    @above_vartx : Array(UInt8)
    @left_vartx : Array(UInt8)

    # Scratch buffers for inter prediction
    @inter_buf0 : Slice(Int16)
    @inter_buf1 : Slice(Int16)
    @inter_htmp : Slice(Int32)

    # Coefficient level & DC sign contexts per plane (indexed in 4px units)
    @above_level : StaticArray(Array(UInt8), 3)
    @left_level : StaticArray(Array(UInt8), 3)
    @above_dc : StaticArray(Array(Int8), 3)
    @left_dc : StaticArray(Array(Int8), 3)

    # Scratch buffers for coeff decoding and 2D inverse transform
    @coeffs : Slice(Int32)
    @levels : Slice(UInt8)
    @tx_tmp : Slice(Int32)

    def initialize(
      @seq : SequenceHeader,
      @fh : FullFrameHeader,
      @fb : FrameBuffer,
      @cdf : CdfContext,
      tile : TileSlice,
      @ref_frames : Array(FrameBuffer?) = Array(FrameBuffer?).new(8, nil),
      @mf : MvRefs::MotionField? = nil,
    )
      @ec = SymbolDecoder.new(tile.data, @fh.disable_cdf_update)
      @mi_row_start = @fh.mi_row_starts[tile.tile_row]
      @mi_row_end = @fh.mi_row_starts[tile.tile_row + 1]
      @mi_col_start = @fh.mi_col_starts[tile.tile_col]
      @mi_col_end = @fh.mi_col_starts[tile.tile_col + 1]
      @current_q_index = @fh.base_q_idx

      tw = @mi_col_end - @mi_col_start
      th = @mi_row_end - @mi_row_start
      @above_part = Array(UInt8).new(tw, 0_u8)
      @left_part = Array(UInt8).new(th, 0_u8)
      @above_tx = Array(UInt8).new(tw, 0_u8)
      @left_tx = Array(UInt8).new(th, 0_u8)
      @above_skip = Array(UInt8).new(tw, 0_u8)
      @left_skip = Array(UInt8).new(th, 0_u8)
      @above_ymode = Array(UInt8).new(tw, DC_PRED.to_u8)
      @left_ymode = Array(UInt8).new(th, DC_PRED.to_u8)
      @above_pal_y = Array(UInt8).new(tw, 0_u8)
      @left_pal_y = Array(UInt8).new(th, 0_u8)
      @above_pal_u = Array(UInt8).new((tw + 1) >> 1, 0_u8)
      @left_pal_u = Array(UInt8).new((th + 1) >> 1, 0_u8)
      @above_pal_colors_y = Array(StaticArray(UInt8, 8)).new(tw, StaticArray(UInt8, 8).new(0_u8))
      @left_pal_colors_y = Array(StaticArray(UInt8, 8)).new(th, StaticArray(UInt8, 8).new(0_u8))
      @above_pal_colors_u = Array(StaticArray(UInt8, 8)).new((tw + 1) >> 1, StaticArray(UInt8, 8).new(0_u8))
      @left_pal_colors_u = Array(StaticArray(UInt8, 8)).new((th + 1) >> 1, StaticArray(UInt8, 8).new(0_u8))

      kf_val = @fh.frame_is_intra ? 1_u8 : 0_u8
      @above_intra = Array(UInt8).new(tw, kf_val)
      @left_intra = Array(UInt8).new(th, kf_val)
      @above_skip_mode = Array(UInt8).new(tw, 0_u8)
      @left_skip_mode = Array(UInt8).new(th, 0_u8)
      @above_comp = Array(UInt8).new(tw, 0_u8)
      @left_comp = Array(UInt8).new(th, 0_u8)
      @above_ref0 = Array(Int8).new(tw, -1_i8)
      @left_ref0 = Array(Int8).new(th, -1_i8)
      @above_ref1 = Array(Int8).new(tw, -1_i8)
      @left_ref1 = Array(Int8).new(th, -1_i8)
      @above_filter = StaticArray[Array(UInt8).new(tw, 3_u8), Array(UInt8).new(tw, 3_u8)]
      @left_filter = StaticArray[Array(UInt8).new(th, 3_u8), Array(UInt8).new(th, 3_u8)]
      @above_vartx = Array(UInt8).new(tw, 4_u8)
      @left_vartx = Array(UInt8).new(th, 4_u8)

      @inter_buf0 = Slice(Int16).new(128 * 128, 0_i16)
      @inter_buf1 = Slice(Int16).new(128 * 128, 0_i16)
      @inter_htmp = Slice(Int32).new(128 * 136, 0)

      @above_level = StaticArray[
        Array(UInt8).new(tw, 0_u8),
        Array(UInt8).new((tw + 1) >> 1, 0_u8),
        Array(UInt8).new((tw + 1) >> 1, 0_u8),
      ]
      @left_level = StaticArray[
        Array(UInt8).new(th, 0_u8),
        Array(UInt8).new((th + 1) >> 1, 0_u8),
        Array(UInt8).new((th + 1) >> 1, 0_u8),
      ]
      @above_dc = StaticArray[
        Array(Int8).new(tw, 0_i8),
        Array(Int8).new((tw + 1) >> 1, 0_i8),
        Array(Int8).new((tw + 1) >> 1, 0_i8),
      ]
      @left_dc = StaticArray[
        Array(Int8).new(th, 0_i8),
        Array(Int8).new((th + 1) >> 1, 0_i8),
        Array(Int8).new((th + 1) >> 1, 0_i8),
      ]

      @coeffs = Slice(Int32).new(32 * 32, 0)
      @levels = Slice(UInt8).new(36 * 36, 0_u8)
      @tx_tmp = Slice(Int32).new(64 * 64, 0)
    end

    def bytes_consumed : Int32
      @ec.bytes_consumed
    end

    def decode_tile : Nil
      sb_size = @seq.use_128x128_superblock? ? BLOCK_128X128 : BLOCK_64X64
      sb_mi = @seq.use_128x128_superblock? ? 32 : 16

      r = @mi_row_start
      while r < @mi_row_end
        # Reset left contexts at the start of each superblock row
        @left_part.fill(0_u8)
        @left_tx.fill(0_u8)
        @left_skip.fill(0_u8)
        @left_ymode.fill(DC_PRED.to_u8)
        @left_pal_y.fill(0_u8)
        @left_pal_u.fill(0_u8)
        @left_intra.fill(@fh.frame_is_intra ? 1_u8 : 0_u8)
        @left_skip_mode.fill(0_u8)
        @left_comp.fill(0_u8)
        @left_ref0.fill(-1_i8)
        @left_ref1.fill(-1_i8)
        @left_filter[0].fill(3_u8)
        @left_filter[1].fill(3_u8)
        @left_vartx.fill(4_u8)
        3.times do |p|
          @left_level[p].fill(0_u8)
          @left_dc[p].fill(0_i8)
        end

        c = @mi_col_start
        while c < @mi_col_end
          @read_deltas = @fh.delta_q_present
          # Clear CDEF index for 64x64 units inside this superblock
          clear_cdef_for_sb(r, c, sb_mi)
          # Decode superblock partition tree
          decode_partition(r, c, sb_size, sb_size)
          c += sb_mi
        end
        r += sb_mi
      end
    end

    private def clear_cdef_for_sb(r : Int32, c : Int32, sb_mi : Int32) : Nil
      r64_end = Math.min((r + sb_mi + 15) >> 4, @fb.cdef_rows)
      c64_end = Math.min((c + sb_mi + 15) >> 4, @fb.cdef_cols)
      ((r >> 4)...r64_end).each do |rr|
        ((c >> 4)...c64_end).each do |cc|
          @fb.cdef_idx[rr * @fb.cdef_cols + cc] = -1_i8
        end
      end
    end

    private def decode_partition(r : Int32, c : Int32, bsize : Int32, sb_size : Int32) : Nil
      return if r >= @mi_row_end || c >= @mi_col_end

      if bsize == BLOCK_4X4
        decode_block(r, c, BLOCK_4X4, sb_size)
        return
      end

      bsl = MI_WIDTH_LOG2[bsize] # 1 (8x8), 2 (16x16), 3 (32x32), 4 (64x64), 5 (128x128)
      half = 1 << (bsl - 1)
      quarter = half >> 1
      has_rows = (r + half) < @fh.mi_rows
      has_cols = (c + half) < @fh.mi_cols

      bl = 5 - bsl # 0 (128), 1 (64), 2 (32), 3 (16), 4 (8)
      avail_u = r > @mi_row_start
      avail_l = c > @mi_col_start
      above_ctx = (avail_u && @above_part[c - @mi_col_start].to_i32 < bsl) ? 1 : 0
      left_ctx = (avail_l && @left_part[r - @mi_row_start].to_i32 < bsl) ? 1 : 0
      ctx = left_ctx * 2 + above_ctx
      pcdf = @cdf.partition(bl, ctx)

      partition = if has_rows && has_cols
                    n_syms = bsize == BLOCK_8X8 ? 3 : (bsize == BLOCK_128X128 ? 7 : 9)
                    @ec.read_symbol(pcdf, n_syms)
                  elsif has_cols
                    # split_or_horz
                    psum = gather_split_or_horz_prob(pcdf, bsize)
                    @ec.read_bool_prob(psum) != 0 ? PARTITION_SPLIT : PARTITION_HORZ
                  elsif has_rows
                    # split_or_vert
                    psum = gather_split_or_vert_prob(pcdf, bsize)
                    @ec.read_bool_prob(psum) != 0 ? PARTITION_SPLIT : PARTITION_VERT
                  else
                    PARTITION_SPLIT
                  end

      sub_horz = SUBSIZE_HORZ[bsize]
      sub_vert = SUBSIZE_VERT[bsize]
      sub_split = SUBSIZE_SPLIT[bsize]

      case partition
      when PARTITION_NONE
        decode_block(r, c, bsize, sb_size)
      when PARTITION_HORZ
        decode_block(r, c, sub_horz, sb_size)
        decode_block(r + half, c, sub_horz, sb_size) if has_rows
      when PARTITION_VERT
        decode_block(r, c, sub_vert, sb_size)
        decode_block(r, c + half, sub_vert, sb_size) if has_cols
      when PARTITION_SPLIT
        decode_partition(r, c, sub_split, sb_size)
        decode_partition(r, c + half, sub_split, sb_size)
        decode_partition(r + half, c, sub_split, sb_size)
        decode_partition(r + half, c + half, sub_split, sb_size)
      when PARTITION_HORZ_A
        decode_block(r, c, sub_split, sb_size)
        decode_block(r, c + half, sub_split, sb_size)
        decode_block(r + half, c, sub_horz, sb_size)
      when PARTITION_HORZ_B
        decode_block(r, c, sub_horz, sb_size)
        decode_block(r + half, c, sub_split, sb_size)
        decode_block(r + half, c + half, sub_split, sb_size)
      when PARTITION_VERT_A
        decode_block(r, c, sub_split, sb_size)
        decode_block(r + half, c, sub_split, sb_size)
        decode_block(r, c + half, sub_vert, sb_size)
      when PARTITION_VERT_B
        decode_block(r, c, sub_vert, sb_size)
        decode_block(r, c + half, sub_split, sb_size)
        decode_block(r + half, c + half, sub_split, sb_size)
      when PARTITION_HORZ_4
        sub4 = SUBSIZE_HORZ_4[bsize]
        4.times do |i|
          decode_block(r + i * quarter, c, sub4, sb_size) if (r + i * quarter) < @mi_row_end
        end
      when PARTITION_VERT_4
        sub4 = SUBSIZE_VERT_4[bsize]
        4.times do |i|
          decode_block(r, c + i * quarter, sub4, sb_size) if (c + i * quarter) < @mi_col_end
        end
      end
    end

    @[AlwaysInline]
    private def prob_of(icdf : Slice(UInt16), sym : Int32) : UInt32
      prev = sym == 0 ? 32768_u32 : icdf[sym - 1].to_u32
      prev - icdf[sym].to_u32
    end

    private def gather_split_or_horz_prob(icdf : Slice(UInt16), bsize : Int32) : UInt32
      # Probability of SPLIT (vs HORZ) when bottom is out of bounds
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
      # Probability of SPLIT (vs VERT) when right is out of bounds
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

    private def decode_block(r : Int32, c : Int32, bsize : Int32, sb_size : Int32) : Nil
      return if r >= @mi_row_end || c >= @mi_col_end

      bw_mi = 1 << MI_WIDTH_LOG2[bsize]
      bh_mi = 1 << MI_HEIGHT_LOG2[bsize]
      avail_u = r > @mi_row_start
      avail_l = c > @mi_col_start
      tr = r - @mi_row_start
      tc = c - @mi_col_start

      # 1. Segment ID (if segmentation enabled)
      seg_id = 0
      if @fh.segmentation_enabled && @fh.segmentation_update_map && @fh.seg_id_pre_skip
        seg_id = read_segment_id(r, c, avail_u, avail_l)
      end

      # 1b. Skip mode (inter frames only, when skip_mode_present && min(bw, bh) >= 8)
      skip_mode = false
      if !@fh.frame_is_intra && @fh.skip_mode_present && Math.min(bw_mi, bh_mi) >= 2 &&
         !(@fh.segmentation_enabled && (@fh.feature_enabled[seg_id][SEG_LVL_SKIP] || @fh.feature_enabled[seg_id][SEG_LVL_REF_FRAME] || @fh.feature_enabled[seg_id][SEG_LVL_GLOBALMV]))
        sm_ctx = (avail_u ? @above_skip_mode[tc].to_i32 : 0) + (avail_l ? @left_skip_mode[tr].to_i32 : 0)
        skip_mode = @ec.read_bool_adapt(@cdf.skip_mode(sm_ctx)) != 0
      end

      # 2. Skip flag
      skip = if skip_mode
               true
             elsif @fh.segmentation_enabled && @fh.feature_enabled[seg_id][SEG_LVL_SKIP]
               true
             else
               skip_ctx = (avail_u ? @above_skip[tc].to_i32 : 0) + (avail_l ? @left_skip[tr].to_i32 : 0)
               @ec.read_bool_adapt(@cdf.skip(skip_ctx)) != 0
             end

      if @fh.segmentation_enabled && @fh.segmentation_update_map && !@fh.seg_id_pre_skip
        seg_id = skip ? 0 : read_segment_id(r, c, avail_u, avail_l)
      end

      # 3. CDEF index (once per 64x64 block, on first non-skipped block)
      if !skip && !@fh.coded_lossless && !@fh.allow_intrabc && @seq.enable_cdef?
        cdef_pos = (r >> 4) * @fb.cdef_cols + (c >> 4)
        if @fb.cdef_idx[cdef_pos] == -1_i8
          @fb.cdef_idx[cdef_pos] = @ec.read_literal(@fh.cdef_bits).to_i8
        end
      end

      # 4. Delta Q and Delta LF
      if @read_deltas && !(bsize == sb_size && skip)
        @read_deltas = false
        read_delta_q_and_lf
      end

      # 5. Intra vs Inter block decoding
      if @fh.frame_is_intra
        decode_intra_block(r, c, tr, tc, bsize, bw_mi, bh_mi, avail_u, avail_l, seg_id, skip, true)
      else
        is_inter = if skip_mode
                     true
                   elsif @fh.segmentation_enabled && @fh.feature_enabled[seg_id][SEG_LVL_REF_FRAME]
                     @fh.feature_data[seg_id][SEG_LVL_REF_FRAME] != INTRA_FRAME
                   elsif @fh.segmentation_enabled && @fh.feature_enabled[seg_id][SEG_LVL_GLOBALMV]
                     true
                   else
                     ictx = get_is_inter_ctx(tr, tc, avail_u, avail_l)
                     @ec.read_bool_adapt(@cdf.is_inter(ictx)) != 0
                   end

        if is_inter
          decode_inter_block(r, c, tr, tc, bsize, bw_mi, bh_mi, avail_u, avail_l, seg_id, skip, skip_mode)
        else
          decode_intra_block(r, c, tr, tc, bsize, bw_mi, bh_mi, avail_u, avail_l, seg_id, skip, false)
        end
      end

      # Update partition contexts
      w_log2 = MI_WIDTH_LOG2[bsize].to_u8
      h_log2 = MI_HEIGHT_LOG2[bsize].to_u8
      w_end = Math.min(tc + bw_mi, @above_part.size)
      h_end = Math.min(tr + bh_mi, @left_part.size)
      (tc...w_end).each { |i| @above_part[i] = w_log2 }
      (tr...h_end).each { |i| @left_part[i] = h_log2 }
    end

    private def read_segment_id(r : Int32, c : Int32, avail_u : Bool, avail_l : Bool) : Int32
      # Simplified segment_id decoding
      ctx = 0
      @ec.read_symbol(@cdf.seg_id(ctx), @fh.last_active_seg_id)
    end

    private def read_delta_q_and_lf : Nil
      abs = @ec.read_symbol(@cdf.delta_q, 3)
      if abs == 3
        rem_bits = @ec.read_literal(3) + 1
        abs = (1 << rem_bits) + @ec.read_literal(rem_bits) + 1
      end
      if abs > 0
        sign = @ec.read_bool
        delta = sign != 0 ? -abs : abs
        @current_q_index = Constants.clamp(@current_q_index + (delta << @fh.delta_q_res), 1, 255)
      end

      if @fh.delta_lf_present
        n_lf = @fh.delta_lf_multi ? 4 : 1
        n_lf.times do |i|
          cdf_idx = @fh.delta_lf_multi ? (i + 1) : 0
          lf_abs = @ec.read_symbol(@cdf.delta_lf(cdf_idx), 3)
          if lf_abs == 3
            rem_bits = @ec.read_literal(3) + 1
            lf_abs = (1 << rem_bits) + @ec.read_literal(rem_bits) + 1
          end
          if lf_abs > 0
            sign = @ec.read_bool
            delta = sign != 0 ? -lf_abs : lf_abs
            @delta_lf[i] = Constants.clamp(@delta_lf[i] + (delta << @fh.delta_lf_res), -63, 63)
          end
        end
        unless @fh.delta_lf_multi
          @delta_lf[1] = @delta_lf[0]
          @delta_lf[2] = @delta_lf[0]
          @delta_lf[3] = @delta_lf[0]
        end
      end
    end

    private def decode_intra_block(
      r : Int32,
      c : Int32,
      tr : Int32,
      tc : Int32,
      bsize : Int32,
      bw_mi : Int32,
      bh_mi : Int32,
      avail_u : Bool,
      avail_l : Bool,
      seg_id : Int32,
      skip : Bool,
      is_keyframe_like : Bool = true,
    ) : Nil
      # IntraBC (if allowed)
      if is_keyframe_like && @fh.allow_intrabc
        use_intrabc = @ec.read_bool_adapt(@cdf.intrabc) != 0
        raise Error.new("IntraBC not supported") if use_intrabc
      end

      # Y intra mode
      y_mode = if is_keyframe_like
                 above_mode = avail_u ? @above_ymode[tc].to_i32 : DC_PRED
                 left_mode = avail_l ? @left_ymode[tr].to_i32 : DC_PRED
                 @ec.read_symbol(@cdf.kf_y_mode(INTRA_MODE_CTX[above_mode], INTRA_MODE_CTX[left_mode]), 12)
               else
                 @ec.read_symbol(@cdf.y_mode(BLOCK_SIZE_GROUP[bsize]), 12)
               end

      # Angle delta Y (when bw_mi_log2 + bh_mi_log2 >= 2)
      angle_delta_y = 0
      if (MI_WIDTH_LOG2[bsize] + MI_HEIGHT_LOG2[bsize]) >= 2 && y_mode >= V_PRED && y_mode <= D67_PRED
        angle_delta_y = @ec.read_symbol(@cdf.angle_delta(y_mode - 1), 6) - 3
      end

      # Has chroma? (4:2:0)
      has_chroma = ((r + bh_mi) & 1) == 0 && ((c + bw_mi) & 1) == 0
      uv_mode = DC_PRED
      angle_delta_uv = 0
      cfl_alpha_u = 0
      cfl_alpha_v = 0
      uv_bsize = Constants.subsampled_bsize(bsize, 1, 1)

      if has_chroma
        cfl_allowed = BLOCK_WIDTH[bsize] <= 32 && BLOCK_HEIGHT[bsize] <= 32
        uv_mode = @ec.read_symbol(@cdf.uv_mode(cfl_allowed ? 1 : 0, y_mode), cfl_allowed ? 13 : 12)
        if uv_mode == UV_CFL_PRED
          cfl_signs = @ec.read_symbol(@cdf.cfl_sign, 7) + 1
          sign_u = cfl_signs // 3
          sign_v = cfl_signs % 3
          if sign_u != 0
            mag_u = @ec.read_symbol(@cdf.cfl_alpha((sign_u - 1) * 3 + sign_v), 15) + 1
            cfl_alpha_u = sign_u == 1 ? -mag_u : mag_u
          end
          if sign_v != 0
            mag_v = @ec.read_symbol(@cdf.cfl_alpha((sign_v - 1) * 3 + sign_u), 15) + 1
            cfl_alpha_v = sign_v == 1 ? -mag_v : mag_v
          end
        elsif (MI_WIDTH_LOG2[bsize] + MI_HEIGHT_LOG2[bsize]) >= 2 && uv_mode >= V_PRED && uv_mode <= D67_PRED
          angle_delta_uv = @ec.read_symbol(@cdf.angle_delta(uv_mode - 1), 6) - 3
        end
      end

      # Palette mode info (when allow_screen_content_tools)
      pal_size_y = 0
      pal_size_uv = 0
      pal_colors_y = StaticArray(UInt8, 8).new(0_u8)
      pal_colors_u = StaticArray(UInt8, 8).new(0_u8)
      pal_colors_v = StaticArray(UInt8, 8).new(0_u8)
      if @fh.allow_screen_content_tools && Math.max(bw_mi, bh_mi) <= 16 && (bw_mi + bh_mi) >= 4
        bctx = MI_WIDTH_LOG2[bsize] + MI_HEIGHT_LOG2[bsize] - 2
        if y_mode == DC_PRED
          pctx = (avail_u && @above_pal_y[tc] > 0_u8 ? 1 : 0) + (avail_l && @left_pal_y[tr] > 0_u8 ? 1 : 0)
          if @ec.read_bool_adapt(@cdf.pal_y(bctx, pctx)) != 0
            pal_size_y = @ec.read_symbol(@cdf.pal_sz(0, bctx), 6) + 2
            pal_colors_y = read_palette_colors_cached(0, pal_size_y, r, tr, tc, avail_u, avail_l)
          end
        end
        if has_chroma && uv_mode == DC_PRED
          if @ec.read_bool_adapt(@cdf.pal_uv(pal_size_y > 0 ? 1 : 0)) != 0
            pal_size_uv = @ec.read_symbol(@cdf.pal_sz(1, bctx), 6) + 2
            ctr_p = ((r & ~1) - @mi_row_start) >> 1
            ctc_p = ((c & ~1) - @mi_col_start) >> 1
            pal_colors_u = read_palette_colors_cached(1, pal_size_uv, r & ~1, ctr_p, ctc_p, avail_u, avail_l)
            pal_colors_v = read_palette_colors_v(pal_size_uv)
          end
        end
      end

      # Filter intra mode info
      use_filter_intra = false
      filter_intra_mode = 0
      if @seq.enable_filter_intra? && y_mode == DC_PRED && pal_size_y == 0 && BLOCK_WIDTH[bsize] <= 32 && BLOCK_HEIGHT[bsize] <= 32
        use_filter_intra = @ec.read_bool_adapt(@cdf.use_filter_intra(bsize)) != 0
        if use_filter_intra
          filter_intra_mode = @ec.read_symbol(@cdf.filter_intra, 4)
        end
      end

      # Palette tokens (color index maps) BEFORE tx_size!
      pal_map_y = pal_size_y > 0 ? decode_palette_map(0, pal_size_y, r, c, bsize) : nil
      pal_map_uv = pal_size_uv > 0 ? decode_palette_map(1, pal_size_uv, r, c, uv_bsize) : nil

      # TX size selection (intra: always read when tx_mode == TX_MODE_SELECT, even if skip!)
      lossless = @fh.lossless_array[seg_id]
      tx_size = if lossless
                  TX_4X4
                elsif @fh.tx_mode == TX_MODE_SELECT && TX_SIZE_SQR_UP[MAX_TX_SIZE_RECT[bsize]] > TX_4X4
                  read_intra_tx_size(bsize, tr, tc, avail_u, avail_l)
                else
                  MAX_TX_SIZE_RECT[bsize]
                end

      uv_tx_size = lossless ? TX_4X4 : MAX_TX_SIZE_RECT[uv_bsize]

      # Quantizers
      q_idx = @fh.get_qindex(false, seg_id, @current_q_index)
      dc_q_y = DC_QLOOKUP_8[Constants.clamp(q_idx + @fh.delta_q_y_dc, 0, 255)]
      ac_q_y = AC_QLOOKUP_8[Constants.clamp(q_idx, 0, 255)]
      dc_q_u = DC_QLOOKUP_8[Constants.clamp(q_idx + @fh.delta_q_u_dc, 0, 255)]
      ac_q_u = AC_QLOOKUP_8[Constants.clamp(q_idx + @fh.delta_q_u_ac, 0, 255)]
      dc_q_v = DC_QLOOKUP_8[Constants.clamp(q_idx + @fh.delta_q_v_dc, 0, 255)]
      ac_q_v = AC_QLOOKUP_8[Constants.clamp(q_idx + @fh.delta_q_v_ac, 0, 255)]

      # Reconstruct Y plane (step through transform blocks)
      reconstruct_intra_plane(
        0, r, c, tr, tc, bsize, tx_size, y_mode, angle_delta_y,
        skip, lossless, q_idx, dc_q_y, ac_q_y,
        pal_size_y, pal_colors_y.to_unsafe, pal_map_y, 0,
      )

      # Reconstruct U and V planes
      if has_chroma
        # Chroma block origin in MI units (aligned to 2 MI = 8 luma px = 4 chroma px)
        cr = r & ~1
        cc = c & ~1
        ctr = (cr - @mi_row_start) >> 1
        ctc = (cc - @mi_col_start) >> 1
        reconstruct_intra_plane(
          1, cr, cc, ctr, ctc, uv_bsize, uv_tx_size, uv_mode, angle_delta_uv,
          skip, lossless, q_idx, dc_q_u, ac_q_u,
          pal_size_uv, pal_colors_u.to_unsafe, pal_map_uv, cfl_alpha_u,
        )
        reconstruct_intra_plane(
          2, cr, cc, ctr, ctc, uv_bsize, uv_tx_size, uv_mode, angle_delta_uv,
          skip, lossless, q_idx, dc_q_v, ac_q_v,
          pal_size_uv, pal_colors_v.to_unsafe, pal_map_uv, cfl_alpha_v,
        )
      end

      # Update above/left contexts & FrameBuffer MI arrays
      tx_w_ctx = (TX_WIDTH_LOG2[tx_size] - 2).to_u8
      tx_h_ctx = (TX_HEIGHT_LOG2[tx_size] - 2).to_u8
      if skip
        max_tx = MAX_TX_SIZE_RECT[bsize]
        tx_w_ctx = (TX_WIDTH_LOG2[max_tx] - 2).to_u8
        tx_h_ctx = (TX_HEIGHT_LOG2[max_tx] - 2).to_u8
      end

      w_end = Math.min(tc + bw_mi, @above_ymode.size)
      h_end = Math.min(tr + bh_mi, @left_ymode.size)
      (tc...w_end).each do |i|
        @above_skip[i] = skip ? 1_u8 : 0_u8
        @above_skip_mode[i] = 0_u8
        @above_intra[i] = 1_u8
        @above_comp[i] = 0_u8
        @above_ref0[i] = -1_i8
        @above_ref1[i] = -1_i8
        @above_ymode[i] = y_mode.to_u8
        @above_tx[i] = tx_w_ctx
        @above_vartx[i] = tx_w_ctx
        @above_pal_y[i] = pal_size_y.to_u8
        @above_pal_colors_y[i] = pal_colors_y if pal_size_y > 0
      end
      (tr...h_end).each do |i|
        @left_skip[i] = skip ? 1_u8 : 0_u8
        @left_skip_mode[i] = 0_u8
        @left_intra[i] = 1_u8
        @left_comp[i] = 0_u8
        @left_ref0[i] = -1_i8
        @left_ref1[i] = -1_i8
        @left_ymode[i] = y_mode.to_u8
        @left_tx[i] = tx_h_ctx
        @left_vartx[i] = tx_h_ctx
        @left_pal_y[i] = pal_size_y.to_u8
        @left_pal_colors_y[i] = pal_colors_y if pal_size_y > 0
      end
      if has_chroma
        ctr_u = ((r & ~1) - @mi_row_start) >> 1
        ctc_u = ((c & ~1) - @mi_col_start) >> 1
        cw_mi = Math.max(1, bw_mi >> 1)
        ch_mi = Math.max(1, bh_mi >> 1)
        cw_end = Math.min(ctc_u + cw_mi, @above_pal_u.size)
        ch_end = Math.min(ctr_u + ch_mi, @left_pal_u.size)
        (ctc_u...cw_end).each do |i|
          @above_pal_u[i] = pal_size_uv.to_u8
          @above_pal_colors_u[i] = pal_colors_u if pal_size_uv > 0
        end
        (ctr_u...ch_end).each do |i|
          @left_pal_u[i] = pal_size_uv.to_u8
          @left_pal_colors_u[i] = pal_colors_u if pal_size_uv > 0
        end
      end

      # Store per-MI metadata in FrameBuffer (for loop filter)
      r_end = Math.min(r + bh_mi, @fb.mi_rows)
      c_end = Math.min(c + bw_mi, @fb.mi_cols)
      dlf = StaticArray[@delta_lf[0].to_i8, @delta_lf[1].to_i8, @delta_lf[2].to_i8, @delta_lf[3].to_i8]
      (r...r_end).each do |rr|
        row_off = rr * @fb.mi_cols
        (c...c_end).each do |cc_i|
          idx = row_off + cc_i
          @fb.mi_bsize[idx] = bsize.to_u8
          @fb.mi_skip[idx] = skip ? 1_u8 : 0_u8
          @fb.mi_is_inter[idx] = 0_u8
          @fb.mi_y_mode[idx] = y_mode.to_u8
          @fb.mi_ref0[idx] = INTRA_FRAME.to_i8
          @fb.mi_ref1[idx] = NONE_FRAME.to_i8
          @fb.mi_tx_size[idx] = tx_size.to_u8
          @fb.mi_uv_tx_size[idx] = uv_tx_size.to_u8
          @fb.mi_seg_id[idx] = seg_id.to_u8
          @fb.mi_delta_lf[idx] = dlf
        end
      end
    end

    private def read_intra_tx_size(bsize : Int32, tr : Int32, tc : Int32, avail_u : Bool, avail_l : Bool) : Int32
      max_tx = MAX_TX_SIZE_RECT[bsize]
      max_sqr = TX_SIZE_SQR_UP[max_tx]
      cat = max_sqr - 1
      n_syms = max_sqr < 2 ? max_sqr : 2

      max_w_log2 = TX_WIDTH_LOG2[max_tx] - 2
      max_h_log2 = TX_HEIGHT_LOG2[max_tx] - 2
      above_v = avail_u ? @above_tx[tc].to_i32 : -1
      left_v = avail_l ? @left_tx[tr].to_i32 : -1
      ctx = (above_v >= max_w_log2 ? 1 : 0) + (left_v >= max_h_log2 ? 1 : 0)
      depth = @ec.read_symbol(@cdf.txsz(cat, ctx), n_syms)
      tx = max_tx
      depth.times { tx = SPLIT_TX_SIZE[tx] }
      tx
    end

    private def reconstruct_intra_plane(
      plane : Int32,
      r : Int32,
      c : Int32,
      tr : Int32,
      tc : Int32,
      bsize : Int32,
      tx_size : Int32,
      mode : Int32,
      angle_delta : Int32,
      skip : Bool,
      lossless : Bool,
      q_idx : Int32,
      dc_q : Int32,
      ac_q : Int32,
      pal_size : Int32,
      pal_colors : Pointer(UInt8),
      pal_map : Array(UInt8)?,
      cfl_alpha : Int32,
    ) : Nil
      sub = plane > 0 ? 1 : 0
      bw = BLOCK_WIDTH[bsize]
      bh = BLOCK_HEIGHT[bsize]
      tw = TX_WIDTH[tx_size]
      th = TX_HEIGHT[tx_size]
      tw4 = tw >> 2
      th4 = th >> 2

      plane_bytes = plane == 0 ? @fb.y_plane : (plane == 1 ? @fb.u_plane : @fb.v_plane)
      stride = plane == 0 ? @fb.y_stride : @fb.uv_stride
      plane_w = plane == 0 ? @fb.width : @fb.uv_width
      plane_h = plane == 0 ? @fb.height : @fb.uv_height

      # Base pixel coordinates in this plane
      base_x = (c * 4) >> sub
      base_y = (r * 4) >> sub

      # Frame boundary in pixels (clip blocks extending past frame edge)
      max_bx = Math.min(bw, ((@fh.mi_cols * 4) >> sub) - base_x)
      max_by = Math.min(bh, ((@fh.mi_rows * 4) >> sub) - base_y)

      # Iterate transform blocks in raster order inside this block
      by = 0
      while by < max_by
        bx = 0
        while bx < max_bx
          px = base_x + bx
          py = base_y + by
          dst = plane_bytes.to_unsafe + py * stride + px

          if pal_size > 0 && pal_map
            # Palette prediction
            th.times do |yy|
              row_dst = dst + yy * stride
              tw.times do |xx|
                row_dst[xx] = pal_colors[pal_map[(by + yy) * bw + (bx + xx)]]
              end
            end
          elsif plane > 0 && mode == UV_CFL_PRED
            # CFL prediction: DC value first, then add scaled luma AC
            have_top = py > ((@mi_row_start * 4) >> sub)
            have_left = px > ((@mi_col_start * 4) >> sub)
            # Compute DC value
            dc_val = compute_dc_value(dst, stride, tw, th, px, py, have_top, have_left, plane_w, plane_h)
            luma_ptr = @fb.y_plane.to_unsafe + (py * 2) * @fb.y_stride + (px * 2)
            IntraPred.predict_cfl(
              dst, stride, tw, th,
              luma_ptr, @fb.y_stride,
              @fb.width - px * 2, @fb.height - py * 2,
              cfl_alpha, dc_val,
            )
          else
            have_top = py > ((@mi_row_start * 4) >> sub)
            have_left = px > ((@mi_col_start * 4) >> sub)
            # Top-right is available if have_top and (bx + tw < bw || top-right of block is inside tile & already decoded)
            have_tr = have_top && (px + tw < ((@mi_col_end * 4) >> sub)) && (by == 0 ? has_top_right_for_block(r, c, bsize, plane) : (bx + tw < bw))
            have_bl = have_left && (py + th < ((@mi_row_end * 4) >> sub)) && (bx == 0 ? has_bottom_left_for_block(r, c, bsize, plane) : false)

            IntraPred.predict(
              dst, stride, px, py, tw, th,
              mode, angle_delta,
              have_top, have_left, have_tr, have_bl,
              plane_w, plane_h,
              @seq.enable_intra_edge_filter?,
            )
          end

          # Coefficient decoding & inverse transform
          tx_tc = tc + (bx >> 2)
          tx_tr = tr + (by >> 2)

          if skip
            tw4.times do |i|
              if tx_tc + i < @above_level[plane].size
                @above_level[plane][tx_tc + i] = 0_u8
                @above_dc[plane][tx_tc + i] = 0_i8
              end
            end
            th4.times do |i|
              if tx_tr + i < @left_level[plane].size
                @left_level[plane][tx_tr + i] = 0_u8
                @left_dc[plane][tx_tr + i] = 0_i8
              end
            end
          else
            # Aggregate above/left level (OR) and DC sign (SUM) contexts across tw4 / th4
            a_lvl = 0
            a_dc = 0
            tw4.times do |i|
              if tx_tc + i < @above_level[plane].size
                a_lvl |= @above_level[plane][tx_tc + i].to_i32
                a_dc += @above_dc[plane][tx_tc + i].to_i32
              end
            end
            l_lvl = 0
            l_dc = 0
            th4.times do |i|
              if tx_tr + i < @left_level[plane].size
                l_lvl |= @left_level[plane][tx_tr + i].to_i32
                l_dc += @left_dc[plane][tx_tr + i].to_i32
              end
            end

            eob, tx_type, cul_level, dc_cat = CoeffDecoder.decode_coeffs(
              @ec, @cdf, plane, tx_size, bsize,
              false, mode, @fh.reduced_tx_set, lossless,
              q_idx, dc_q, ac_q,
              a_lvl, l_lvl, a_dc, l_dc,
              @coeffs.to_unsafe, @levels.to_unsafe,
            )

            if eob > 0
              Transforms.inverse_transform_add(
                @coeffs.to_unsafe, tx_size, tx_type, lossless,
                dst, stride, @tx_tmp.to_unsafe,
              )
            end

            dc_val_ctx = dc_cat == 1 ? -1_i8 : (dc_cat == 2 ? 1_i8 : 0_i8)
            tw4.times do |i|
              if tx_tc + i < @above_level[plane].size
                @above_level[plane][tx_tc + i] = cul_level.to_u8
                @above_dc[plane][tx_tc + i] = dc_val_ctx
              end
            end
            th4.times do |i|
              if tx_tr + i < @left_level[plane].size
                @left_level[plane][tx_tr + i] = cul_level.to_u8
                @left_dc[plane][tx_tr + i] = dc_val_ctx
              end
            end
          end

          bx += tw
        end
        by += th
      end
    end

    private def compute_dc_value(
      dst : Pointer(UInt8),
      stride : Int32,
      w : Int32,
      h : Int32,
      x0 : Int32,
      y0 : Int32,
      have_top : Bool,
      have_left : Bool,
      plane_w : Int32,
      plane_h : Int32,
    ) : Int32
      return 128 if !have_top && !have_left
      sum = 0
      cnt = 0
      if have_top
        top_row = dst - stride
        w.times do |x|
          xx = Math.min(x, plane_w - 1 - x0)
          xx = 0 if xx < 0
          sum += top_row[xx].to_i32
        end
        cnt += w
      end
      if have_left
        h.times do |y|
          yy = Math.min(y, plane_h - 1 - y0)
          yy = 0 if yy < 0
          sum += (dst + yy * stride - 1).value.to_i32
        end
        cnt += h
      end
      (sum + (cnt >> 1)) // cnt
    end

    # Exact causal top-right / bottom-left availability check (checks if neighbor MI has been decoded)
    private def has_top_right_for_block(r : Int32, c : Int32, bsize : Int32, plane : Int32) : Bool
      bw_mi = 1 << MI_WIDTH_LOG2[bsize]
      c_tr = c + bw_mi
      return false if c_tr >= @mi_col_end || r <= @mi_row_start
      @fb.mi_bsize[(r - 1) * @fb.mi_cols + c_tr] != 255_u8
    end

    private def has_bottom_left_for_block(r : Int32, c : Int32, bsize : Int32, plane : Int32) : Bool
      bh_mi = 1 << MI_HEIGHT_LOG2[bsize]
      r_bl = r + bh_mi
      return false if r_bl >= @mi_row_end || c <= @mi_col_start
      @fb.mi_bsize[r_bl * @fb.mi_cols + (c - 1)] != 255_u8
    end

    # Palette color decoding with neighbor color cache (AV1 Spec Section 5.11.46)
    private def read_palette_colors_cached(
      plane : Int32,
      n_colors : Int32,
      r : Int32,
      tr : Int32,
      tc : Int32,
      avail_u : Bool,
      avail_l : Bool,
    ) : StaticArray(UInt8, 8)
      colors = StaticArray(UInt8, 8).new(0_u8)
      # Build sorted unique neighbor palette cache
      above_n = 0
      left_n = 0
      above_c = StaticArray(UInt8, 8).new(0_u8)
      left_c = StaticArray(UInt8, 8).new(0_u8)
      if plane == 0
        if avail_u && (r & 15) != 0 && @above_pal_y[tc] > 0_u8
          above_n = @above_pal_y[tc].to_i32
          above_c = @above_pal_colors_y[tc]
        end
        if avail_l && @left_pal_y[tr] > 0_u8
          left_n = @left_pal_y[tr].to_i32
          left_c = @left_pal_colors_y[tr]
        end
      else
        if avail_u && (r & 15) != 0 && @above_pal_u[tc] > 0_u8
          above_n = @above_pal_u[tc].to_i32
          above_c = @above_pal_colors_u[tc]
        end
        if avail_l && @left_pal_u[tr] > 0_u8
          left_n = @left_pal_u[tr].to_i32
          left_c = @left_pal_colors_u[tr]
        end
      end

      cache = StaticArray(UInt8, 16).new(0_u8)
      cache_n = 0
      ai = 0
      li = 0
      while ai < above_n && li < left_n
        av = above_c[ai]
        lv = left_c[li]
        if av < lv
          cache[cache_n] = av
          cache_n += 1
          ai += 1
        elsif lv < av
          cache[cache_n] = lv
          cache_n += 1
          li += 1
        else
          cache[cache_n] = av
          cache_n += 1
          ai += 1
          li += 1
        end
      end
      while ai < above_n
        cache[cache_n] = above_c[ai]
        cache_n += 1
        ai += 1
      end
      while li < left_n
        cache[cache_n] = left_c[li]
        cache_n += 1
        li += 1
      end

      idx = 0
      cache_n.times do |i|
        if @ec.read_bool != 0
          colors[idx] = cache[i]
          idx += 1
          break if idx == n_colors
        end
      end

      if idx < n_colors
        colors[idx] = @ec.read_literal(8).to_u8
        idx += 1
        if idx < n_colors
          bits = 5 + @ec.read_literal(2) # bpc - 3 + read_literal(2) = 5..8 bits for 8-bit
          min_val = plane == 0 ? 1 : 0
          prev = colors[idx - 1].to_i32
          while idx < n_colors
            delta = @ec.read_literal(bits)
            prev = Math.min(prev + delta + min_val, 255)
            colors[idx] = prev.to_u8
            idx += 1
            if prev + min_val >= 255
              while idx < n_colors
                colors[idx] = 255_u8
                idx += 1
              end
              break
            end
            rem = 255 - prev - min_val
            max_bits = rem <= 0 ? 1 : rem.bit_length
            bits = max_bits if max_bits < bits
          end
        end
      end

      # Sort colors[0...n_colors] ascending (insertion sort)
      (1...n_colors).each do |i|
        key = colors[i]
        j = i - 1
        while j >= 0 && colors[j] > key
          colors[j + 1] = colors[j]
          j -= 1
        end
        colors[j + 1] = key
      end
      colors
    end

    private def read_palette_colors_v(n_colors : Int32) : StaticArray(UInt8, 8)
      colors = StaticArray(UInt8, 8).new(0_u8)
      if @ec.read_bool != 0
        bits = 4 + @ec.read_literal(2) # bpc - 4 + read_literal(2) = 4..7 bits for 8-bit
        val = @ec.read_literal(8)
        colors[0] = val.to_u8
        (1...n_colors).each do |i|
          delta = @ec.read_literal(bits)
          if delta > 0
            sign = @ec.read_bool
            delta = -delta if sign != 0
          end
          val = (val + delta) & 0xFF
          colors[i] = val.to_u8
        end
      else
        n_colors.times { |i| colors[i] = @ec.read_literal(8).to_u8 }
      end
      colors
    end

    # Exact AV1 Spec Section 5.11.48 Palette Color Map Decoding
    private def decode_palette_map(is_uv : Int32, n_colors : Int32, r : Int32, c : Int32, bsize : Int32) : Array(UInt8)
      bw = BLOCK_WIDTH[bsize]
      bh = BLOCK_HEIGHT[bsize]
      sub = is_uv
      base_x = (c * 4) >> sub
      base_y = (r * 4) >> sub
      rows = Math.min(bh, ((@fh.mi_rows * 4) >> sub) - base_y)
      cols = Math.min(bw, ((@fh.mi_cols * 4) >> sub) - base_x)

      map = Array(UInt8).new(bw * bh, 0_u8)
      map[0] = @ec.read_ns(n_colors).to_u8

      scores = StaticArray(Int32, 8).new(0)
      order = StaticArray(Int32, 8).new(0)

      (1...(rows + cols - 1)).each do |d|
        r_start = Math.max(0, d - cols + 1)
        r_end = Math.min(d, rows - 1)
        # AV1 Spec Section 5.11.48: iterate r from r_start..r_end (or c from min(d, cols-1) down to max(0, d-rows+1), same!)
        (r_start..r_end).each do |yy|
          xx = d - yy
          n_colors.times do |k|
            scores[k] = 0
            order[k] = k
          end
          if xx > 0
            scores[map[yy * bw + (xx - 1)]] += 2
          end
          if yy > 0
            scores[map[(yy - 1) * bw + xx]] += 2
          end
          if xx > 0 && yy > 0
            scores[map[(yy - 1) * bw + (xx - 1)]] += 1
          end

          # Insertion sort order[0...n_colors] by (scores DESC, color_idx ASC)
          (1...n_colors).each do |i|
            key_c = order[i]
            key_s = scores[key_c]
            j = i - 1
            while j >= 0 && scores[order[j]] < key_s
              order[j + 1] = order[j]
              j -= 1
            end
            order[j + 1] = key_c
          end

          s0 = scores[order[0]]
          s1 = n_colors > 1 ? scores[order[1]] : 0
          ctx = case s0
                when 5 then 4
                when 4 then 3
                when 3 then 2
                else
                  s1 == 2 ? 1 : 0
                end

          sym = @ec.read_symbol(@cdf.color_map(is_uv, n_colors - 2, ctx), n_colors - 1)
          map[yy * bw + xx] = order[sym].to_u8
        end
      end

      # Extend right/bottom edges if block clipped to frame boundary
      rows.times do |yy|
        last = map[yy * bw + cols - 1]
        (cols...bw).each { |xx| map[yy * bw + xx] = last }
      end
      (rows...bh).each do |yy|
        bw.times { |xx| map[yy * bw + xx] = map[(rows - 1) * bw + xx] }
      end

      map
    end
  end
end
