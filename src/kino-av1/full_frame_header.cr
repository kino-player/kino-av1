module Kino::AV1
  # Reference frame state needed during frame header parsing (order hints, dimensions).
  struct RefFrameMeta
    property valid : Bool = false
    property width : Int32 = 0
    property height : Int32 = 0
    property render_width : Int32 = 0
    property render_height : Int32 = 0
    property order_hint : Int32 = 0
    property frame_type : FrameType = FrameType::KeyFrame
  end

  # Complete parsed AV1 uncompressed frame header (AV1 Spec Section 5.9.2).
  class FullFrameHeader
    include Constants

    property show_existing_frame : Bool = false
    property frame_to_show_map_idx : Int32 = 0
    property frame_type : FrameType = FrameType::KeyFrame
    property frame_is_intra : Bool = true
    property show_frame : Bool = true
    property showable_frame : Bool = false
    property error_resilient_mode : Bool = false
    property disable_cdf_update : Bool = false
    property allow_screen_content_tools : Bool = false
    property force_integer_mv : Bool = false
    property current_frame_id : UInt32 = 0_u32
    property frame_size_override_flag : Bool = false
    property order_hint : Int32 = 0
    property primary_ref_frame : Int32 = PRIMARY_REF_NONE
    property refresh_frame_flags : Int32 = 0xFF

    property frame_width : Int32 = 0
    property frame_height : Int32 = 0
    property upscaled_width : Int32 = 0
    property render_width : Int32 = 0
    property render_height : Int32 = 0
    property mi_cols : Int32 = 0
    property mi_rows : Int32 = 0
    property allow_intrabc : Bool = false

    property ref_order_hint : StaticArray(Int32, 8) = StaticArray(Int32, 8).new(0)
    property ref_frame_idx : StaticArray(Int32, 7) = StaticArray(Int32, 7).new(0)
    property ref_frame_sign_bias : StaticArray(Int32, 8) = StaticArray(Int32, 8).new(0)

    property allow_high_precision_mv : Bool = false
    property interpolation_filter : Int32 = EIGHTTAP_REGULAR
    property is_motion_mode_switchable : Bool = false
    property use_ref_frame_mvs : Bool = false
    property disable_frame_end_update_cdf : Bool = false

    # Tile info
    property tile_cols : Int32 = 1
    property tile_rows : Int32 = 1
    property tile_cols_log2 : Int32 = 0
    property tile_rows_log2 : Int32 = 0
    property mi_col_starts : Array(Int32) = [] of Int32
    property mi_row_starts : Array(Int32) = [] of Int32
    property context_update_tile_id : Int32 = 0
    property tile_size_bytes : Int32 = 4

    # Quantization
    property base_q_idx : Int32 = 0
    property delta_q_y_dc : Int32 = 0
    property delta_q_u_dc : Int32 = 0
    property delta_q_u_ac : Int32 = 0
    property delta_q_v_dc : Int32 = 0
    property delta_q_v_ac : Int32 = 0
    property using_qmatrix : Bool = false
    property qm_y : Int32 = 15
    property qm_u : Int32 = 15
    property qm_v : Int32 = 15
    property coded_lossless : Bool = false
    property all_lossless : Bool = false
    property lossless_array : StaticArray(Bool, 8) = StaticArray(Bool, 8).new(false)
    property seg_qm_level : StaticArray(StaticArray(Int32, 8), 3) = StaticArray(StaticArray(Int32, 8), 3).new(StaticArray(Int32, 8).new(15))

    # Segmentation
    property segmentation_enabled : Bool = false
    property segmentation_update_map : Bool = false
    property segmentation_temporal_update : Bool = false
    property segmentation_update_data : Bool = false
    property feature_enabled : StaticArray(StaticArray(Bool, 8), 8) = StaticArray(StaticArray(Bool, 8), 8).new(StaticArray(Bool, 8).new(false))
    property feature_data : StaticArray(StaticArray(Int32, 8), 8) = StaticArray(StaticArray(Int32, 8), 8).new(StaticArray(Int32, 8).new(0))
    property seg_id_pre_skip : Bool = false
    property last_active_seg_id : Int32 = 0

    # Delta Q & Delta LF
    property delta_q_present : Bool = false
    property delta_q_res : Int32 = 0
    property delta_lf_present : Bool = false
    property delta_lf_res : Int32 = 0
    property delta_lf_multi : Bool = false

    # Loop filter
    property loop_filter_level : StaticArray(Int32, 4) = StaticArray(Int32, 4).new(0)
    property loop_filter_sharpness : Int32 = 0
    property loop_filter_delta_enabled : Bool = false
    property loop_filter_delta_update : Bool = false
    property loop_filter_ref_deltas : StaticArray(Int32, 8) = StaticArray[1, 0, 0, 0, -1, 0, -1, -1]
    property loop_filter_mode_deltas : StaticArray(Int32, 2) = StaticArray[0, 0]

    # CDEF
    property cdef_damping : Int32 = 3
    property cdef_bits : Int32 = 0
    property cdef_y_pri_strength : StaticArray(Int32, 8) = StaticArray(Int32, 8).new(0)
    property cdef_y_sec_strength : StaticArray(Int32, 8) = StaticArray(Int32, 8).new(0)
    property cdef_uv_pri_strength : StaticArray(Int32, 8) = StaticArray(Int32, 8).new(0)
    property cdef_uv_sec_strength : StaticArray(Int32, 8) = StaticArray(Int32, 8).new(0)

    # Loop restoration
    property lr_type : StaticArray(Int32, 3) = StaticArray(Int32, 3).new(0)
    property lr_unit_size : StaticArray(Int32, 3) = StaticArray(Int32, 3).new(0)
    property uses_lr : Bool = false

    # TX / Reference / Skip mode
    property tx_mode : Int32 = TX_MODE_SELECT
    property reference_select : Bool = false
    property skip_mode_present : Bool = false
    property skip_mode_frame : StaticArray(Int32, 2) = StaticArray[0, 0]
    property allow_warped_motion : Bool = false
    property reduced_tx_set : Bool = false

    # Global motion
    property gm_type : StaticArray(Int32, 8) = StaticArray(Int32, 8).new(0)
    property gm_params : StaticArray(StaticArray(Int32, 6), 8) = StaticArray(StaticArray(Int32, 6), 8).new(StaticArray[0, 0, 65536, 0, 0, 65536])

    # Byte offset into OBU payload where tile_group_obu starts (after byte_align)
    property header_bytes : Int32 = 0

    def keyframe? : Bool
      !@show_existing_frame && @frame_type.key_frame?
    end

    def self.parse(
      payload : Bytes,
      seq : SequenceHeader,
      ref_meta : StaticArray(RefFrameMeta, 8),
      *,
      prev_gm_params : StaticArray(StaticArray(Int32, 6), 8)? = nil,
      prev_lf_ref_deltas : StaticArray(Int32, 8)? = nil,
      prev_lf_mode_deltas : StaticArray(Int32, 2)? = nil,
      prev_seg_enabled : StaticArray(StaticArray(Bool, 8), 8)? = nil,
      prev_seg_data : StaticArray(StaticArray(Int32, 8), 8)? = nil,
    ) : FullFrameHeader
      fh = new
      br = BitReader.new(payload)
      fh.parse_uncompressed_header(br, seq, ref_meta,
        prev_gm_params: prev_gm_params,
        prev_lf_ref_deltas: prev_lf_ref_deltas,
        prev_lf_mode_deltas: prev_lf_mode_deltas,
        prev_seg_enabled: prev_seg_enabled,
        prev_seg_data: prev_seg_data,
      )
      fh
    end

    def parse_uncompressed_header(
      br : BitReader,
      seq : SequenceHeader,
      ref_meta : StaticArray(RefFrameMeta, 8),
      *,
      prev_gm_params : StaticArray(StaticArray(Int32, 6), 8)? = nil,
      prev_lf_ref_deltas : StaticArray(Int32, 8)? = nil,
      prev_lf_mode_deltas : StaticArray(Int32, 2)? = nil,
      prev_seg_enabled : StaticArray(StaticArray(Bool, 8), 8)? = nil,
      prev_seg_data : StaticArray(StaticArray(Int32, 8), 8)? = nil,
    ) : Nil
      id_len = seq.frame_id_numbers_present_flag? ? (seq.additional_frame_id_length_minus_1.to_i32 + seq.delta_frame_id_length_minus_2.to_i32 + 3) : 0
      all_frames = (1 << NUM_REF_FRAMES) - 1

      if seq.reduced_still_picture_header?
        @show_existing_frame = false
        @frame_type = FrameType::KeyFrame
        @frame_is_intra = true
        @show_frame = true
        @showable_frame = false
        @error_resilient_mode = true
        @disable_cdf_update = false
        @allow_screen_content_tools = seq.seq_force_screen_content_tools == 2_u8 ? false : (seq.seq_force_screen_content_tools != 0_u8)
        @force_integer_mv = true
        @frame_size_override_flag = false
        @order_hint = 0
        @primary_ref_frame = PRIMARY_REF_NONE
        @refresh_frame_flags = all_frames
        parse_frame_size(br, seq)
        parse_render_size(br)
        @allow_intrabc = false
        @disable_frame_end_update_cdf = true
      else
        @show_existing_frame = br.read_bool
        if @show_existing_frame
          @frame_to_show_map_idx = br.read_bits(3).to_i32
          if seq.frame_id_numbers_present_flag?
            br.skip_bits(id_len) # display_frame_id
          end
          @frame_type = ref_meta[@frame_to_show_map_idx].frame_type
          @show_frame = true
          br.byte_align
          @header_bytes = br.byte_pos
          return
        end

        @frame_type = FrameType.from_value(br.read_bits(2).to_u8)
        @frame_is_intra = @frame_type.key_frame? || @frame_type.intra_only_frame?
        @show_frame = br.read_bool
        if @show_frame
          @showable_frame = !@frame_type.key_frame?
        else
          @showable_frame = br.read_bool
        end

        if @frame_type.switch_frame? || (@frame_type.key_frame? && @show_frame)
          @error_resilient_mode = true
        else
          @error_resilient_mode = br.read_bool
        end

        @disable_cdf_update = br.read_bool
        if seq.seq_force_screen_content_tools == SequenceHeader::SELECT_SCREEN_CONTENT_TOOLS
          @allow_screen_content_tools = br.read_bool
        else
          @allow_screen_content_tools = seq.seq_force_screen_content_tools != 0_u8
        end

        if @allow_screen_content_tools
          if seq.seq_force_integer_mv == SequenceHeader::SELECT_INTEGER_MV
            @force_integer_mv = br.read_bool
          else
            @force_integer_mv = seq.seq_force_integer_mv != 0_u8
          end
        else
          @force_integer_mv = false
        end
        @force_integer_mv = true if @frame_is_intra

        if seq.frame_id_numbers_present_flag?
          @current_frame_id = br.read_bits(id_len)
        end

        @frame_size_override_flag = @frame_type.switch_frame? ? true : br.read_bool
        @order_hint = seq.enable_order_hint? ? br.read_bits(seq.order_hint_bits.to_i32).to_i32 : 0

        @primary_ref_frame = (@frame_is_intra || @error_resilient_mode) ? PRIMARY_REF_NONE : br.read_bits(3).to_i32

        if @frame_type.switch_frame? || (@frame_type.key_frame? && @show_frame)
          @refresh_frame_flags = all_frames
        else
          @refresh_frame_flags = br.read_bits(8).to_i32
        end

        if !@frame_is_intra || @refresh_frame_flags != all_frames
          if @error_resilient_mode && seq.enable_order_hint?
            NUM_REF_FRAMES.times do |i|
              @ref_order_hint[i] = br.read_bits(seq.order_hint_bits.to_i32).to_i32
            end
          else
            NUM_REF_FRAMES.times do |i|
              @ref_order_hint[i] = ref_meta[i].order_hint
            end
          end
        else
          NUM_REF_FRAMES.times do |i|
            @ref_order_hint[i] = ref_meta[i].order_hint
          end
        end

        if @frame_is_intra
          parse_frame_size(br, seq)
          parse_render_size(br)
          if @allow_screen_content_tools && @upscaled_width == @frame_width
            @allow_intrabc = br.read_bool
          end
        else
          frame_refs_short_signaling = seq.enable_order_hint? ? br.read_bool : false
          if frame_refs_short_signaling
            last_frame_idx = br.read_bits(3).to_i32
            gold_frame_idx = br.read_bits(3).to_i32
            set_frame_refs(last_frame_idx, gold_frame_idx, seq)
          else
            REFS_PER_FRAME.times do |i|
              @ref_frame_idx[i] = br.read_bits(3).to_i32
              if seq.frame_id_numbers_present_flag?
                br.skip_bits(seq.delta_frame_id_length_minus_2.to_i32 + 2)
              end
            end
          end

          if @frame_size_override_flag && !@error_resilient_mode
            parse_frame_size_with_refs(br, seq, ref_meta)
          else
            parse_frame_size(br, seq)
            parse_render_size(br)
          end

          @allow_high_precision_mv = @force_integer_mv ? false : br.read_bool
          @interpolation_filter = parse_interpolation_filter(br)
          @is_motion_mode_switchable = br.read_bool
          @use_ref_frame_mvs = (@error_resilient_mode || !seq.enable_ref_frame_mvs?) ? false : br.read_bool

          # Compute RefFrameSignBias (AV1 Spec Section 5.9.2)
          REFS_PER_FRAME.times do |i|
            ref_frame = LAST_FRAME + i
            hint = @ref_order_hint[@ref_frame_idx[i]]
            if !seq.enable_order_hint?
              @ref_frame_sign_bias[ref_frame] = 0
            else
              @ref_frame_sign_bias[ref_frame] = Constants.get_relative_dist(hint, @order_hint, seq.order_hint_bits.to_i32, true) > 0 ? 1 : 0
            end
          end
        end

        @disable_frame_end_update_cdf = @disable_cdf_update ? true : br.read_bool
      end

      # Load previous loop filter deltas & segmentation if primary_ref_frame != PRIMARY_REF_NONE
      if @primary_ref_frame != PRIMARY_REF_NONE
        @loop_filter_ref_deltas = prev_lf_ref_deltas if prev_lf_ref_deltas
        @loop_filter_mode_deltas = prev_lf_mode_deltas if prev_lf_mode_deltas
        @feature_enabled = prev_seg_enabled if prev_seg_enabled
        @feature_data = prev_seg_data if prev_seg_data
      end

      parse_tile_info(br, seq)
      parse_quantization_params(br, seq)
      parse_segmentation_params(br)
      parse_delta_q_params(br)
      parse_delta_lf_params(br)

      # Compute coded_lossless / all_lossless
      @coded_lossless = true
      MAX_SEGMENTS.times do |seg_id|
        qindex = get_qindex(true, seg_id)
        lossless = (qindex == 0 && @delta_q_y_dc == 0 && @delta_q_u_ac == 0 && @delta_q_u_dc == 0 && @delta_q_v_ac == 0 && @delta_q_v_dc == 0)
        @lossless_array[seg_id] = lossless
        @coded_lossless = false unless lossless
      end
      @all_lossless = @coded_lossless && (@frame_width == @upscaled_width)

      parse_loop_filter_params(br, seq)
      parse_cdef_params(br, seq)
      parse_lr_params(br, seq)
      parse_tx_mode(br)
      parse_frame_reference_mode(br)
      parse_skip_mode_params(br, seq)

      if @frame_is_intra || @error_resilient_mode || !seq.enable_warped_motion?
        @allow_warped_motion = false
      else
        @allow_warped_motion = br.read_bool
      end

      @reduced_tx_set = br.read_bool
      parse_global_motion_params(br, prev_gm_params)
      parse_film_grain_params(br, seq)

      br.byte_align
      @header_bytes = br.byte_pos
    end

    def get_qindex(ignore_delta_q : Bool, segment_id : Int32, current_q_index : Int32 = -1) : Int32
      if @segmentation_enabled && @feature_enabled[segment_id][SEG_LVL_ALT_Q]
        data = @feature_data[segment_id][SEG_LVL_ALT_Q]
        qindex = @base_q_idx + data
        if !ignore_delta_q && @delta_q_present && current_q_index >= 0
          qindex = current_q_index + data
        end
        return Constants.clamp(qindex, 0, 255)
      elsif !ignore_delta_q && @delta_q_present && current_q_index >= 0
        return current_q_index
      else
        return @base_q_idx
      end
    end

    private def parse_frame_size(br : BitReader, seq : SequenceHeader) : Nil
      if @frame_size_override_flag
        w_bits = Math.max(1, (seq.max_frame_width - 1).bit_length)
        h_bits = Math.max(1, (seq.max_frame_height - 1).bit_length)
        @frame_width = br.read_bits(w_bits).to_i32 + 1
        @frame_height = br.read_bits(h_bits).to_i32 + 1
      else
        @frame_width = seq.max_frame_width
        @frame_height = seq.max_frame_height
      end
      parse_superres_params(br, seq)
      compute_image_size
    end

    private def parse_frame_size_with_refs(br : BitReader, seq : SequenceHeader, ref_meta : StaticArray(RefFrameMeta, 8)) : Nil
      found_ref = false
      REFS_PER_FRAME.times do |i|
        found_ref = br.read_bool
        if found_ref
          idx = @ref_frame_idx[i]
          @upscaled_width = ref_meta[idx].width
          @frame_width = @upscaled_width
          @frame_height = ref_meta[idx].height
          @render_width = ref_meta[idx].render_width
          @render_height = ref_meta[idx].render_height
          break
        end
      end
      unless found_ref
        parse_frame_size(br, seq)
        parse_render_size(br)
      else
        parse_superres_params(br, seq)
        compute_image_size
      end
    end

    private def parse_superres_params(br : BitReader, seq : SequenceHeader) : Nil
      if seq.enable_superres?
        use_superres = br.read_bool
        if use_superres
          coded_denom = br.read_bits(3).to_i32
          denom = coded_denom + 9
          @upscaled_width = @frame_width
          @frame_width = (@upscaled_width * 8 + (denom // 2)) // denom
          return
        end
      end
      @upscaled_width = @frame_width
    end

    private def compute_image_size : Nil
      @mi_cols = 2 * ((@frame_width + 7) >> 3)
      @mi_rows = 2 * ((@frame_height + 7) >> 3)
    end

    private def parse_render_size(br : BitReader) : Nil
      if br.read_bool
        @render_width = br.read_bits(16).to_i32 + 1
        @render_height = br.read_bits(16).to_i32 + 1
      else
        @render_width = @upscaled_width
        @render_height = @frame_height
      end
    end

    private def parse_interpolation_filter(br : BitReader) : Int32
      if br.read_bool
        SWITCHABLE
      else
        br.read_bits(2).to_i32
      end
    end

    private def parse_tile_info(br : BitReader, seq : SequenceHeader) : Nil
      sb_cols = seq.use_128x128_superblock? ? ((@mi_cols + 31) >> 5) : ((@mi_cols + 15) >> 4)
      sb_rows = seq.use_128x128_superblock? ? ((@mi_rows + 31) >> 5) : ((@mi_rows + 15) >> 4)
      sb_shift = seq.use_128x128_superblock? ? 5 : 4
      sb_size = sb_shift + 2
      max_tile_width_sb = MAX_TILE_WIDTH >> sb_size
      max_tile_area_sb = MAX_TILE_AREA >> (2 * sb_size)

      min_log2_tile_cols = Constants.tile_log2(max_tile_width_sb, sb_cols)
      max_log2_tile_cols = Constants.tile_log2(1, Math.min(sb_cols, MAX_TILE_COLS))
      max_log2_tile_rows = Constants.tile_log2(1, Math.min(sb_rows, MAX_TILE_ROWS))
      min_log2_tiles = Math.max(min_log2_tile_cols, Constants.tile_log2(max_tile_area_sb, sb_rows * sb_cols))

      uniform_tile_spacing_flag = br.read_bool
      @mi_col_starts.clear
      @mi_row_starts.clear

      if uniform_tile_spacing_flag
        @tile_cols_log2 = min_log2_tile_cols
        while @tile_cols_log2 < max_log2_tile_cols
          break unless br.read_bool
          @tile_cols_log2 += 1
        end
        tile_width_sb = (sb_cols + (1 << @tile_cols_log2) - 1) >> @tile_cols_log2
        i = 0
        start_sb = 0
        while start_sb < sb_cols
          @mi_col_starts << (start_sb << sb_shift)
          i += 1
          start_sb += tile_width_sb
        end
        @mi_col_starts << @mi_cols
        @tile_cols = i

        min_log2_tile_rows = Math.max(min_log2_tiles - @tile_cols_log2, 0)
        @tile_rows_log2 = min_log2_tile_rows
        while @tile_rows_log2 < max_log2_tile_rows
          break unless br.read_bool
          @tile_rows_log2 += 1
        end
        tile_height_sb = (sb_rows + (1 << @tile_rows_log2) - 1) >> @tile_rows_log2
        i = 0
        start_sb = 0
        while start_sb < sb_rows
          @mi_row_starts << (start_sb << sb_shift)
          i += 1
          start_sb += tile_height_sb
        end
        @mi_row_starts << @mi_rows
        @tile_rows = i
      else
        widest_tile_sb = 0
        start_sb = 0
        i = 0
        while start_sb < sb_cols
          @mi_col_starts << (start_sb << sb_shift)
          max_width = Math.min(sb_cols - start_sb, max_tile_width_sb)
          width_in_sbs_minus_1 = br.read_ns(max_width).to_i32
          size_sb = width_in_sbs_minus_1 + 1
          widest_tile_sb = Math.max(size_sb, widest_tile_sb)
          start_sb += size_sb
          i += 1
        end
        @mi_col_starts << @mi_cols
        @tile_cols = i
        @tile_cols_log2 = Constants.tile_log2(1, @tile_cols)

        max_tile_height_sb = if min_log2_tiles > 0
                               Math.max(max_tile_area_sb >> (min_log2_tiles + 1), 1)
                             else
                               max_tile_area_sb
                             end
        max_tile_height_sb = Math.max(max_tile_height_sb // widest_tile_sb, 1) if widest_tile_sb > 0 && min_log2_tiles > 0

        start_sb = 0
        i = 0
        while start_sb < sb_rows
          @mi_row_starts << (start_sb << sb_shift)
          max_height = Math.min(sb_rows - start_sb, max_tile_height_sb)
          height_in_sbs_minus_1 = br.read_ns(max_height).to_i32
          size_sb = height_in_sbs_minus_1 + 1
          start_sb += size_sb
          i += 1
        end
        @mi_row_starts << @mi_rows
        @tile_rows = i
        @tile_rows_log2 = Constants.tile_log2(1, @tile_rows)
      end

      if @tile_cols_log2 > 0 || @tile_rows_log2 > 0
        @context_update_tile_id = br.read_bits(@tile_rows_log2 + @tile_cols_log2).to_i32
        @tile_size_bytes = br.read_bits(2).to_i32 + 1
      else
        @context_update_tile_id = 0
        @tile_size_bytes = 4
      end
    end

    private def parse_quantization_params(br : BitReader, seq : SequenceHeader) : Nil
      @base_q_idx = br.read_bits(8).to_i32
      @delta_q_y_dc = read_delta_q(br)
      if seq.color_config.num_planes > 1
        diff_uv_delta = seq.color_config.separate_uv_delta_q? ? br.read_bool : false
        @delta_q_u_dc = read_delta_q(br)
        @delta_q_u_ac = read_delta_q(br)
        if diff_uv_delta
          @delta_q_v_dc = read_delta_q(br)
          @delta_q_v_ac = read_delta_q(br)
        else
          @delta_q_v_dc = @delta_q_u_dc
          @delta_q_v_ac = @delta_q_u_ac
        end
      else
        @delta_q_u_dc = 0
        @delta_q_u_ac = 0
        @delta_q_v_dc = 0
        @delta_q_v_ac = 0
      end

      @using_qmatrix = br.read_bool
      if @using_qmatrix
        @qm_y = br.read_bits(4).to_i32
        @qm_u = br.read_bits(4).to_i32
        @qm_v = seq.color_config.separate_uv_delta_q? ? br.read_bits(4).to_i32 : @qm_u
      end
    end

    private def read_delta_q(br : BitReader) : Int32
      br.read_bool ? br.read_su(7) : 0
    end

    private def parse_segmentation_params(br : BitReader) : Nil
      @segmentation_enabled = br.read_bool
      if @segmentation_enabled
        if @primary_ref_frame == PRIMARY_REF_NONE
          @segmentation_update_map = true
          @segmentation_temporal_update = false
          @segmentation_update_data = true
        else
          @segmentation_update_map = br.read_bool
          @segmentation_temporal_update = @segmentation_update_map ? br.read_bool : false
          @segmentation_update_data = br.read_bool
        end

        if @segmentation_update_data
          MAX_SEGMENTS.times do |i|
            fe = StaticArray(Bool, 8).new(false)
            fd = StaticArray(Int32, 8).new(0)
            SEG_LVL_MAX.times do |j|
              enabled = br.read_bool
              fe[j] = enabled
              if enabled
                bits = SEG_FEATURE_BITS[j]
                limit = SEG_FEATURE_MAX[j]
                val = if SEG_FEATURE_SIGNED[j]
                        bits > 0 ? Constants.clamp(br.read_su(bits + 1), -limit, limit) : 0
                      else
                        bits > 0 ? Constants.clamp(br.read_bits(bits).to_i32, 0, limit) : 0
                      end
                fd[j] = val
              end
            end
            @feature_enabled[i] = fe
            @feature_data[i] = fd
          end
        end
      else
        MAX_SEGMENTS.times do |i|
          @feature_enabled[i] = StaticArray(Bool, 8).new(false)
          @feature_data[i] = StaticArray(Int32, 8).new(0)
        end
      end

      @seg_id_pre_skip = false
      @last_active_seg_id = 0
      MAX_SEGMENTS.times do |i|
        SEG_LVL_MAX.times do |j|
          if @feature_enabled[i][j]
            @last_active_seg_id = i
            @seg_id_pre_skip = true if j >= SEG_LVL_REF_FRAME
          end
        end
      end
    end

    private def parse_delta_q_params(br : BitReader) : Nil
      @delta_q_res = 0
      @delta_q_present = false
      if @base_q_idx > 0
        @delta_q_present = br.read_bool
      end
      if @delta_q_present
        @delta_q_res = br.read_bits(2).to_i32
      end
    end

    private def parse_delta_lf_params(br : BitReader) : Nil
      @delta_lf_present = false
      @delta_lf_res = 0
      @delta_lf_multi = false
      if @delta_q_present
        unless @allow_intrabc
          @delta_lf_present = br.read_bool
        end
        if @delta_lf_present
          @delta_lf_res = br.read_bits(2).to_i32
          @delta_lf_multi = br.read_bool
        end
      end
    end

    private def parse_loop_filter_params(br : BitReader, seq : SequenceHeader) : Nil
      if @coded_lossless || @allow_intrabc
        @loop_filter_level = StaticArray[0, 0, 0, 0]
        @loop_filter_ref_deltas = StaticArray[1, 0, 0, 0, -1, 0, -1, -1]
        @loop_filter_mode_deltas = StaticArray[0, 0]
        return
      end

      @loop_filter_level[0] = br.read_bits(6).to_i32
      @loop_filter_level[1] = br.read_bits(6).to_i32
      if seq.color_config.num_planes > 1
        if @loop_filter_level[0] != 0 || @loop_filter_level[1] != 0
          @loop_filter_level[2] = br.read_bits(6).to_i32
          @loop_filter_level[3] = br.read_bits(6).to_i32
        end
      end
      @loop_filter_sharpness = br.read_bits(3).to_i32
      @loop_filter_delta_enabled = br.read_bool
      if @loop_filter_delta_enabled
        @loop_filter_delta_update = br.read_bool
        if @loop_filter_delta_update
          TOTAL_REFS_PER_FRAME.times do |i|
            if br.read_bool
              @loop_filter_ref_deltas[i] = br.read_su(7)
            end
          end
          2.times do |i|
            if br.read_bool
              @loop_filter_mode_deltas[i] = br.read_su(7)
            end
          end
        end
      end
    end

    private def parse_cdef_params(br : BitReader, seq : SequenceHeader) : Nil
      if @coded_lossless || @allow_intrabc || !seq.enable_cdef?
        @cdef_bits = 0
        @cdef_y_pri_strength[0] = 0
        @cdef_y_sec_strength[0] = 0
        @cdef_uv_pri_strength[0] = 0
        @cdef_uv_sec_strength[0] = 0
        @cdef_damping = 3
        return
      end

      @cdef_damping = br.read_bits(2).to_i32 + 3
      @cdef_bits = br.read_bits(2).to_i32
      num_cdef = 1 << @cdef_bits
      num_cdef.times do |i|
        @cdef_y_pri_strength[i] = br.read_bits(4).to_i32
        sec = br.read_bits(2).to_i32
        @cdef_y_sec_strength[i] = sec == 3 ? 4 : sec
        if seq.color_config.num_planes > 1
          @cdef_uv_pri_strength[i] = br.read_bits(4).to_i32
          sec_uv = br.read_bits(2).to_i32
          @cdef_uv_sec_strength[i] = sec_uv == 3 ? 4 : sec_uv
        end
      end
    end

    private def parse_lr_params(br : BitReader, seq : SequenceHeader) : Nil
      if @all_lossless || @allow_intrabc || !seq.enable_restoration?
        @lr_type = StaticArray[0, 0, 0]
        @uses_lr = false
        return
      end

      @uses_lr = false
      uses_chroma_lr = false
      remap_lr_type = StaticArray[RESTORE_NONE, RESTORE_SWITCHABLE, RESTORE_WIENER, RESTORE_SGRPROJ]

      seq.color_config.num_planes.times do |i|
        lr_t = br.read_bits(2).to_i32
        @lr_type[i] = remap_lr_type[lr_t]
        if @lr_type[i] != RESTORE_NONE
          @uses_lr = true
          uses_chroma_lr = true if i > 0
        end
      end

      if @uses_lr
        lr_unit_shift = if seq.use_128x128_superblock?
                          br.read_bits(1).to_i32 + 1
                        else
                          s = br.read_bits(1).to_i32
                          s > 0 ? s + br.read_bits(1).to_i32 : 0
                        end
        @lr_unit_size[0] = 1 << (6 + lr_unit_shift)
        lr_uv_shift = (seq.color_config.subsampling_x == 1_u8 && seq.color_config.subsampling_y == 1_u8 && uses_chroma_lr) ? br.read_bits(1).to_i32 : 0
        @lr_unit_size[1] = @lr_unit_size[0] >> lr_uv_shift
        @lr_unit_size[2] = @lr_unit_size[1]
      end
    end

    private def parse_tx_mode(br : BitReader) : Nil
      if @coded_lossless
        @tx_mode = ONLY_4X4
      else
        @tx_mode = br.read_bool ? TX_MODE_SELECT : TX_MODE_LARGEST
      end
    end

    private def parse_frame_reference_mode(br : BitReader) : Nil
      @reference_select = @frame_is_intra ? false : br.read_bool
    end

    private def parse_skip_mode_params(br : BitReader, seq : SequenceHeader) : Nil
      skip_mode_allowed = false
      if @frame_is_intra || !@reference_select || !seq.enable_order_hint?
        skip_mode_allowed = false
      else
        forward_idx = -1
        backward_idx = -1
        forward_hint = 0
        backward_hint = 0
        REFS_PER_FRAME.times do |i|
          ref_hint = @ref_order_hint[@ref_frame_idx[i]]
          dist = Constants.get_relative_dist(ref_hint, @order_hint, seq.order_hint_bits.to_i32, true)
          if dist < 0
            if forward_idx < 0 || Constants.get_relative_dist(ref_hint, forward_hint, seq.order_hint_bits.to_i32, true) > 0
              forward_idx = i
              forward_hint = ref_hint
            end
          elsif dist > 0
            if backward_idx < 0 || Constants.get_relative_dist(ref_hint, backward_hint, seq.order_hint_bits.to_i32, true) < 0
              backward_idx = i
              backward_hint = ref_hint
            end
          end
        end

        if forward_idx < 0
          skip_mode_allowed = false
        elsif backward_idx >= 0
          skip_mode_allowed = true
          @skip_mode_frame[0] = LAST_FRAME + Math.min(forward_idx, backward_idx)
          @skip_mode_frame[1] = LAST_FRAME + Math.max(forward_idx, backward_idx)
        else
          second_forward_idx = -1
          second_forward_hint = 0
          REFS_PER_FRAME.times do |i|
            ref_hint = @ref_order_hint[@ref_frame_idx[i]]
            if Constants.get_relative_dist(ref_hint, forward_hint, seq.order_hint_bits.to_i32, true) < 0
              if second_forward_idx < 0 || Constants.get_relative_dist(ref_hint, second_forward_hint, seq.order_hint_bits.to_i32, true) > 0
                second_forward_idx = i
                second_forward_hint = ref_hint
              end
            end
          end
          if second_forward_idx < 0
            skip_mode_allowed = false
          else
            skip_mode_allowed = true
            @skip_mode_frame[0] = LAST_FRAME + Math.min(forward_idx, second_forward_idx)
            @skip_mode_frame[1] = LAST_FRAME + Math.max(forward_idx, second_forward_idx)
          end
        end
      end

      @skip_mode_present = skip_mode_allowed ? br.read_bool : false
    end

    private def parse_global_motion_params(br : BitReader, prev_gm_params : StaticArray(StaticArray(Int32, 6), 8)?) : Nil
      (LAST_FRAME..ALTREF_FRAME).each do |ref|
        @gm_type[ref] = GM_IDENTITY
        @gm_params[ref] = StaticArray[0, 0, 1 << WARPEDMODEL_PREC_BITS, 0, 0, 1 << WARPEDMODEL_PREC_BITS]
      end
      return if @frame_is_intra

      (LAST_FRAME..ALTREF_FRAME).each do |ref|
        type = GM_IDENTITY
        if br.read_bool   # is_global
          if br.read_bool # is_rot_zoom
            type = GM_ROTZOOM
          else
            type = br.read_bool ? GM_TRANSLATION : GM_AFFINE
          end
        end
        @gm_type[ref] = type

        params = @gm_params[ref]
        prev = prev_gm_params ? prev_gm_params[ref] : StaticArray[0, 0, 1 << WARPEDMODEL_PREC_BITS, 0, 0, 1 << WARPEDMODEL_PREC_BITS]

        if type >= GM_ROTZOOM
          params[2] = read_global_param(br, type, prev[2], 2)
          params[3] = read_global_param(br, type, prev[3], 3)
          if type == GM_AFFINE
            params[4] = read_global_param(br, type, prev[4], 4)
            params[5] = read_global_param(br, type, prev[5], 5)
          else
            params[4] = -params[3]
            params[5] = params[2]
          end
        end
        if type >= GM_TRANSLATION
          params[0] = read_global_param(br, type, prev[0], 0)
          params[1] = read_global_param(br, type, prev[1], 1)
        end
        @gm_params[ref] = params
      end
    end

    private def read_global_param(br : BitReader, type : Int32, prev_param : Int32, idx : Int32) : Int32
      abs_bits = GM_ABS_ALPHA_BITS
      prec_bits = GM_ALPHA_PREC_BITS
      if idx < 2
        if type == GM_TRANSLATION
          abs_bits = GM_ABS_TRANS_ONLY_BITS - (@allow_high_precision_mv ? 0 : 1)
          prec_bits = GM_TRANS_ONLY_PREC_BITS - (@allow_high_precision_mv ? 0 : 1)
        else
          abs_bits = GM_ABS_TRANS_BITS
          prec_bits = GM_TRANS_PREC_BITS
        end
      end
      prec_diff = WARPEDMODEL_PREC_BITS - prec_bits
      round = (idx % 3) == 2 ? (1 << WARPEDMODEL_PREC_BITS) : 0
      sub = (idx % 3) == 2 ? (1 << prec_bits) : 0
      mx = 1 << abs_bits
      r = (prev_param >> prec_diff) - sub
      v = decode_signed_subexp_with_ref(br, -mx, mx + 1, r)
      (v << prec_diff) + round
    end

    private def decode_signed_subexp_with_ref(br : BitReader, low : Int32, high : Int32, r : Int32) : Int32
      x = decode_unsigned_subexp_with_ref(br, high - low, r - low)
      x + low
    end

    private def decode_unsigned_subexp_with_ref(br : BitReader, mx : Int32, r : Int32) : Int32
      v = decode_subexp(br, mx)
      if (r << 1) <= mx
        inverse_recenter(r, v)
      else
        mx - 1 - inverse_recenter(mx - 1 - r, v)
      end
    end

    private def decode_subexp(br : BitReader, num_syms : Int32) : Int32
      i = 0
      mk = 0
      k = 3
      loop do
        b2 = i != 0 ? (k + i - 1) : k
        a = 1 << b2
        if num_syms <= mk + 3 * a
          return br.read_ns(num_syms - mk).to_i32 + mk
        else
          if br.read_bool
            i += 1
            mk += a
          else
            return br.read_bits(b2).to_i32 + mk
          end
        end
      end
    end

    private def inverse_recenter(r : Int32, v : Int32) : Int32
      if v > 2 * r
        v
      elsif (v & 1) != 0
        r - ((v + 1) >> 1)
      else
        r + (v >> 1)
      end
    end

    private def parse_film_grain_params(br : BitReader, seq : SequenceHeader) : Nil
      return if !seq.film_grain_params_present? || (!@show_frame && !@showable_frame)
      apply_grain = br.read_bool
      return unless apply_grain

      br.skip_bits(16) # grain_seed
      update_grain = @frame_type.inter_frame? ? br.read_bool : true
      unless update_grain
        br.skip_bits(3) # film_grain_params_ref_idx
        return
      end

      num_y_points = br.read_bits(4).to_i32
      br.skip_bits(num_y_points * 16)
      chroma_scaling_from_luma = seq.color_config.mono_chrome? ? false : br.read_bool
      num_cb_points = 0
      num_cr_points = 0
      unless seq.color_config.mono_chrome? || chroma_scaling_from_luma || (seq.color_config.subsampling_x == 1_u8 && seq.color_config.subsampling_y == 1_u8 && num_y_points == 0)
        num_cb_points = br.read_bits(4).to_i32
        br.skip_bits(num_cb_points * 16)
        num_cr_points = br.read_bits(4).to_i32
        br.skip_bits(num_cr_points * 16)
      end
      br.skip_bits(2) # grain_scaling_minus_8
      ar_coeff_lag = br.read_bits(2).to_i32
      num_pos_luma = 2 * ar_coeff_lag * (ar_coeff_lag + 1)
      num_pos_chroma = num_pos_luma + (num_y_points > 0 ? 1 : 0)
      br.skip_bits(num_pos_luma * 8) if num_y_points > 0
      br.skip_bits(num_pos_chroma * 8) if chroma_scaling_from_luma || num_cb_points > 0
      br.skip_bits(num_pos_chroma * 8) if chroma_scaling_from_luma || num_cr_points > 0
      br.skip_bits(4) # ar_coeff_shift_minus_6, grain_scale_shift
      if num_cb_points > 0
        br.skip_bits(25) # cb_mult, cb_luma_mult, cb_offset
      end
      if num_cr_points > 0
        br.skip_bits(25) # cr_mult, cr_luma_mult, cr_offset
      end
      br.skip_bits(2) # overlap_flag, clip_to_restricted_range
    end

    # AV1 Spec Section 7.8: Set frame refs (when frame_refs_short_signaling == 1).
    private def set_frame_refs(last_frame_idx : Int32, gold_frame_idx : Int32, seq : SequenceHeader) : Nil
      REFS_PER_FRAME.times { |i| @ref_frame_idx[i] = -1 }
      @ref_frame_idx[LAST_FRAME - LAST_FRAME] = last_frame_idx
      @ref_frame_idx[GOLDEN_FRAME - LAST_FRAME] = gold_frame_idx

      used = StaticArray(Bool, 8).new(false)
      used[last_frame_idx] = true
      used[gold_frame_idx] = true

      cur_frame_hint = 1 << (seq.order_hint_bits.to_i32 - 1)
      shifted = StaticArray(Int32, 8).new(0)
      NUM_REF_FRAMES.times do |i|
        shifted[i] = cur_frame_hint + Constants.get_relative_dist(@ref_order_hint[i], @order_hint, seq.order_hint_bits.to_i32, true)
      end

      last_hint = shifted[last_frame_idx]
      gold_hint = shifted[gold_frame_idx]

      # ALTREF_FRAME = find_latest_backward
      ref = find_latest_backward(shifted, used, cur_frame_hint)
      if ref >= 0
        @ref_frame_idx[ALTREF_FRAME - LAST_FRAME] = ref
        used[ref] = true
      end
      # BWDREF_FRAME = find_earliest_backward
      ref = find_earliest_backward(shifted, used, cur_frame_hint)
      if ref >= 0
        @ref_frame_idx[BWDREF_FRAME - LAST_FRAME] = ref
        used[ref] = true
      end
      # ALTREF2_FRAME = find_earliest_backward
      ref = find_earliest_backward(shifted, used, cur_frame_hint)
      if ref >= 0
        @ref_frame_idx[ALTREF2_FRAME - LAST_FRAME] = ref
        used[ref] = true
      end

      # Remaining refs in priority order
      ref_frame_list = StaticArray[LAST2_FRAME, LAST3_FRAME, BWDREF_FRAME, ALTREF2_FRAME, ALTREF_FRAME]
      ref_frame_list.each do |rf|
        if @ref_frame_idx[rf - LAST_FRAME] < 0
          r = find_latest_forward(shifted, used, cur_frame_hint)
          if r >= 0
            @ref_frame_idx[rf - LAST_FRAME] = r
            used[r] = true
          end
        end
      end

      # Fallback: earliest frame overall
      earliest = -1
      earliest_hint = Int32::MAX
      NUM_REF_FRAMES.times do |i|
        if earliest < 0 || shifted[i] < earliest_hint
          earliest = i
          earliest_hint = shifted[i]
        end
      end
      REFS_PER_FRAME.times do |i|
        @ref_frame_idx[i] = earliest if @ref_frame_idx[i] < 0
      end
    end

    private def find_latest_backward(shifted : StaticArray(Int32, 8), used : StaticArray(Bool, 8), cur : Int32) : Int32
      ref = -1
      latest = 0
      NUM_REF_FRAMES.times do |i|
        hint = shifted[i]
        if !used[i] && hint >= cur && (ref < 0 || hint >= latest)
          ref = i
          latest = hint
        end
      end
      ref
    end

    private def find_earliest_backward(shifted : StaticArray(Int32, 8), used : StaticArray(Bool, 8), cur : Int32) : Int32
      ref = -1
      earliest = 0
      NUM_REF_FRAMES.times do |i|
        hint = shifted[i]
        if !used[i] && hint >= cur && (ref < 0 || hint < earliest)
          ref = i
          earliest = hint
        end
      end
      ref
    end

    private def find_latest_forward(shifted : StaticArray(Int32, 8), used : StaticArray(Bool, 8), cur : Int32) : Int32
      ref = -1
      latest = 0
      NUM_REF_FRAMES.times do |i|
        hint = shifted[i]
        if !used[i] && hint < cur && (ref < 0 || hint >= latest)
          ref = i
          latest = hint
        end
      end
      ref
    end
  end

  # Represents a single slice of tile compressed data within a tile group.
  struct TileSlice
    getter tile_num : Int32
    getter tile_row : Int32
    getter tile_col : Int32
    getter data : Bytes

    def initialize(@tile_num : Int32, @tile_row : Int32, @tile_col : Int32, @data : Bytes)
    end
  end

  # Parses `tile_group_obu()` (AV1 Spec Section 5.11.1) into individual `TileSlice`s.
  module TileGroup
    def self.parse(payload : Bytes, fh : FullFrameHeader) : Array(TileSlice)
      num_tiles = fh.tile_cols * fh.tile_rows
      br = BitReader.new(payload)
      tile_start_and_end_present = num_tiles > 1 ? br.read_bool : false
      if num_tiles == 1 || !tile_start_and_end_present
        tg_start = 0
        tg_end = num_tiles - 1
      else
        tile_bits = fh.tile_cols_log2 + fh.tile_rows_log2
        tg_start = br.read_bits(tile_bits).to_i32
        tg_end = br.read_bits(tile_bits).to_i32
      end
      br.byte_align
      pos = br.byte_pos

      tiles = [] of TileSlice
      (tg_start..tg_end).each do |tile_num|
        tile_row = tile_num // fh.tile_cols
        tile_col = tile_num % fh.tile_cols
        last_tile = (tile_num == tg_end)
        tile_size = if last_tile
                      payload.size - pos
                    else
                      sz = 0
                      fh.tile_size_bytes.times do |b|
                        sz |= payload[pos + b].to_i32 << (b * 8)
                      end
                      pos += fh.tile_size_bytes
                      sz + 1
                    end
        raise Error.new("Truncated AV1 tile #{tile_num}: need #{tile_size}, have #{payload.size - pos}") if tile_size < 0 || pos + tile_size > payload.size
        tiles << TileSlice.new(tile_num, tile_row, tile_col, payload[pos, tile_size])
        pos += tile_size
      end
      tiles
    end
  end
end
