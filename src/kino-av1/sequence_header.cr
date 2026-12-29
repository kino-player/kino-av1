module Kino::AV1
  # AV1 `color_config()` parsed from `OBU_SEQUENCE_HEADER` (AV1 Spec Section 5.5.2).
  struct ColorConfig
    getter? high_bitdepth : Bool
    getter? twelve_bit : Bool
    getter bit_depth : Int32
    getter? mono_chrome : Bool
    getter color_primaries : UInt8
    getter transfer_characteristics : UInt8
    getter matrix_coefficients : UInt8
    getter? color_range : Bool
    getter subsampling_x : UInt8
    getter subsampling_y : UInt8
    getter chroma_sample_position : UInt8
    getter? separate_uv_delta_q : Bool

    def initialize(
      *,
      @high_bitdepth : Bool = false,
      @twelve_bit : Bool = false,
      @bit_depth : Int32 = 8,
      @mono_chrome : Bool = false,
      @color_primaries : UInt8 = 2_u8,
      @transfer_characteristics : UInt8 = 2_u8,
      @matrix_coefficients : UInt8 = 2_u8,
      @color_range : Bool = false,
      @subsampling_x : UInt8 = 1_u8,
      @subsampling_y : UInt8 = 1_u8,
      @chroma_sample_position : UInt8 = 0_u8,
      @separate_uv_delta_q : Bool = false,
    )
    end

    def full_range? : Bool
      @color_range
    end

    def limited_range? : Bool
      !@color_range
    end

    def num_planes : Int32
      @mono_chrome ? 1 : 3
    end
  end

  # Parsed `OBU_SEQUENCE_HEADER` (AV1 Spec Section 5.5.1).
  struct SequenceHeader
    SELECT_SCREEN_CONTENT_TOOLS = 2_u8
    SELECT_INTEGER_MV           = 2_u8

    getter seq_profile : UInt8
    getter? still_picture : Bool
    getter? reduced_still_picture_header : Bool
    getter operating_points_cnt_minus_1 : UInt8
    getter operating_point_idc : Array(UInt16)
    getter seq_level_idx : Array(UInt8)
    getter seq_tier : Array(UInt8)
    getter? initial_display_delay_present_flag : Bool
    getter initial_display_delay_present_for_this_op : Array(Bool)
    getter initial_display_delay_minus_1 : Array(UInt8)
    getter max_frame_width : Int32
    getter max_frame_height : Int32
    getter? frame_id_numbers_present_flag : Bool
    getter delta_frame_id_length_minus_2 : UInt8
    getter additional_frame_id_length_minus_1 : UInt8
    getter? use_128x128_superblock : Bool
    getter? enable_filter_intra : Bool
    getter? enable_intra_edge_filter : Bool
    getter? enable_interintra_compound : Bool
    getter? enable_masked_compound : Bool
    getter? enable_warped_motion : Bool
    getter? enable_dual_filter : Bool
    getter? enable_order_hint : Bool
    getter? enable_jnt_comp : Bool
    getter? enable_ref_frame_mvs : Bool
    getter seq_force_screen_content_tools : UInt8
    getter seq_force_integer_mv : UInt8
    getter order_hint_bits : UInt8
    getter? enable_superres : Bool
    getter? enable_cdef : Bool
    getter? enable_restoration : Bool
    getter color_config : ColorConfig
    getter? film_grain_params_present : Bool

    def initialize(
      *,
      @seq_profile : UInt8,
      @still_picture : Bool,
      @reduced_still_picture_header : Bool,
      @operating_points_cnt_minus_1 : UInt8,
      @operating_point_idc : Array(UInt16),
      @seq_level_idx : Array(UInt8),
      @seq_tier : Array(UInt8),
      @initial_display_delay_present_flag : Bool,
      @initial_display_delay_present_for_this_op : Array(Bool),
      @initial_display_delay_minus_1 : Array(UInt8),
      @max_frame_width : Int32,
      @max_frame_height : Int32,
      @frame_id_numbers_present_flag : Bool,
      @delta_frame_id_length_minus_2 : UInt8,
      @additional_frame_id_length_minus_1 : UInt8,
      @use_128x128_superblock : Bool,
      @enable_filter_intra : Bool,
      @enable_intra_edge_filter : Bool,
      @enable_interintra_compound : Bool,
      @enable_masked_compound : Bool,
      @enable_warped_motion : Bool,
      @enable_dual_filter : Bool,
      @enable_order_hint : Bool,
      @enable_jnt_comp : Bool,
      @enable_ref_frame_mvs : Bool,
      @seq_force_screen_content_tools : UInt8,
      @seq_force_integer_mv : UInt8,
      @order_hint_bits : UInt8,
      @enable_superres : Bool,
      @enable_cdef : Bool,
      @enable_restoration : Bool,
      @color_config : ColorConfig,
      @film_grain_params_present : Bool,
    )
    end

    def width : Int32
      @max_frame_width
    end

    def height : Int32
      @max_frame_height
    end

    def bit_depth : Int32
      @color_config.bit_depth
    end

    def seq_level_idx_0 : UInt8
      @seq_level_idx[0]? || 0_u8
    end

    def seq_tier_0 : UInt8
      @seq_tier[0]? || 0_u8
    end

    # Parses an `OBU_SEQUENCE_HEADER` payload (excluding OBU header/size bytes).
    def self.parse(payload : Bytes) : SequenceHeader
      br = BitReader.new(payload)

      seq_profile = br.read_bits(3).to_u8
      raise Error.new("Invalid AV1 seq_profile: #{seq_profile}") if seq_profile > 2_u8

      still_picture = br.read_bool
      reduced_still_picture_header = br.read_bool

      operating_point_idc = [] of UInt16
      seq_level_idx = [] of UInt8
      seq_tier = [] of UInt8
      initial_display_delay_present_for_this_op = [] of Bool
      initial_display_delay_minus_1 = [] of UInt8
      initial_display_delay_present_flag = false
      operating_points_cnt_minus_1 = 0_u8

      if reduced_still_picture_header
        operating_point_idc << 0_u16
        seq_level_idx << br.read_bits(5).to_u8
        seq_tier << 0_u8
        initial_display_delay_present_for_this_op << false
        initial_display_delay_minus_1 << 0_u8
      else
        timing_info_present_flag = br.read_bool
        decoder_model_info_present_flag = false
        buffer_delay_length_minus_1 = 0_u8

        if timing_info_present_flag
          # timing_info()
          br.skip_bits(32) # num_units_in_display_tick
          br.skip_bits(32) # time_scale
          equal_picture_interval = br.read_bool
          br.read_uvlc if equal_picture_interval # num_ticks_per_picture_minus_1

          decoder_model_info_present_flag = br.read_bool
          if decoder_model_info_present_flag
            # decoder_model_info()
            buffer_delay_length_minus_1 = br.read_bits(5).to_u8
            br.skip_bits(32) # num_units_in_decoding_tick
            br.skip_bits(5)  # buffer_removal_time_length_minus_1
            br.skip_bits(5)  # frame_presentation_time_length_minus_1
          end
        end

        initial_display_delay_present_flag = br.read_bool
        operating_points_cnt_minus_1 = br.read_bits(5).to_u8

        (operating_points_cnt_minus_1.to_i32 + 1).times do
          operating_point_idc << br.read_bits(12).to_u16
          lvl = br.read_bits(5).to_u8
          seq_level_idx << lvl
          tier = lvl > 7_u8 ? br.read_bits(1).to_u8 : 0_u8
          seq_tier << tier

          if decoder_model_info_present_flag
            decoder_model_present = br.read_bool
            if decoder_model_present
              n = buffer_delay_length_minus_1.to_i32 + 1
              br.skip_bits(n) # decoder_buffer_delay
              br.skip_bits(n) # encoder_buffer_delay
              br.skip_bits(1) # low_delay_mode_flag
            end
          end

          if initial_display_delay_present_flag
            delay_present = br.read_bool
            initial_display_delay_present_for_this_op << delay_present
            if delay_present
              initial_display_delay_minus_1 << br.read_bits(4).to_u8
            else
              initial_display_delay_minus_1 << 0_u8
            end
          else
            initial_display_delay_present_for_this_op << false
            initial_display_delay_minus_1 << 0_u8
          end
        end
      end

      frame_width_bits_minus_1 = br.read_bits(4).to_i32
      frame_height_bits_minus_1 = br.read_bits(4).to_i32
      max_frame_width = br.read_bits(frame_width_bits_minus_1 + 1).to_i32 + 1
      max_frame_height = br.read_bits(frame_height_bits_minus_1 + 1).to_i32 + 1

      frame_id_numbers_present_flag = reduced_still_picture_header ? false : br.read_bool
      delta_frame_id_length_minus_2 = 0_u8
      additional_frame_id_length_minus_1 = 0_u8
      if frame_id_numbers_present_flag
        delta_frame_id_length_minus_2 = br.read_bits(4).to_u8
        additional_frame_id_length_minus_1 = br.read_bits(3).to_u8
      end

      use_128x128_superblock = br.read_bool
      enable_filter_intra = br.read_bool
      enable_intra_edge_filter = br.read_bool

      if reduced_still_picture_header
        enable_interintra_compound = false
        enable_masked_compound = false
        enable_warped_motion = false
        enable_dual_filter = false
        enable_order_hint = false
        enable_jnt_comp = false
        enable_ref_frame_mvs = false
        seq_force_screen_content_tools = SELECT_SCREEN_CONTENT_TOOLS
        seq_force_integer_mv = SELECT_INTEGER_MV
        order_hint_bits = 0_u8
      else
        enable_interintra_compound = br.read_bool
        enable_masked_compound = br.read_bool
        enable_warped_motion = br.read_bool
        enable_dual_filter = br.read_bool
        enable_order_hint = br.read_bool
        if enable_order_hint
          enable_jnt_comp = br.read_bool
          enable_ref_frame_mvs = br.read_bool
        else
          enable_jnt_comp = false
          enable_ref_frame_mvs = false
        end

        seq_choose_screen_content_tools = br.read_bool
        seq_force_screen_content_tools = if seq_choose_screen_content_tools
                                           SELECT_SCREEN_CONTENT_TOOLS
                                         else
                                           br.read_bits(1).to_u8
                                         end

        seq_force_integer_mv = if seq_force_screen_content_tools > 0_u8
                                 seq_choose_integer_mv = br.read_bool
                                 seq_choose_integer_mv ? SELECT_INTEGER_MV : br.read_bits(1).to_u8
                               else
                                 SELECT_INTEGER_MV
                               end

        order_hint_bits = if enable_order_hint
                            (br.read_bits(3) + 1_u32).to_u8
                          else
                            0_u8
                          end
      end

      enable_superres = br.read_bool
      enable_cdef = br.read_bool
      enable_restoration = br.read_bool

      color_config = parse_color_config(br, seq_profile)
      film_grain_params_present = br.read_bool

      new(
        seq_profile: seq_profile,
        still_picture: still_picture,
        reduced_still_picture_header: reduced_still_picture_header,
        operating_points_cnt_minus_1: operating_points_cnt_minus_1,
        operating_point_idc: operating_point_idc,
        seq_level_idx: seq_level_idx,
        seq_tier: seq_tier,
        initial_display_delay_present_flag: initial_display_delay_present_flag,
        initial_display_delay_present_for_this_op: initial_display_delay_present_for_this_op,
        initial_display_delay_minus_1: initial_display_delay_minus_1,
        max_frame_width: max_frame_width,
        max_frame_height: max_frame_height,
        frame_id_numbers_present_flag: frame_id_numbers_present_flag,
        delta_frame_id_length_minus_2: delta_frame_id_length_minus_2,
        additional_frame_id_length_minus_1: additional_frame_id_length_minus_1,
        use_128x128_superblock: use_128x128_superblock,
        enable_filter_intra: enable_filter_intra,
        enable_intra_edge_filter: enable_intra_edge_filter,
        enable_interintra_compound: enable_interintra_compound,
        enable_masked_compound: enable_masked_compound,
        enable_warped_motion: enable_warped_motion,
        enable_dual_filter: enable_dual_filter,
        enable_order_hint: enable_order_hint,
        enable_jnt_comp: enable_jnt_comp,
        enable_ref_frame_mvs: enable_ref_frame_mvs,
        seq_force_screen_content_tools: seq_force_screen_content_tools,
        seq_force_integer_mv: seq_force_integer_mv,
        order_hint_bits: order_hint_bits,
        enable_superres: enable_superres,
        enable_cdef: enable_cdef,
        enable_restoration: enable_restoration,
        color_config: color_config,
        film_grain_params_present: film_grain_params_present,
      )
    end

    # Parses the first `OBU_SEQUENCE_HEADER` found in an OBU stream.
    def self.from_bitstream(data : Bytes) : SequenceHeader?
      OBU.parse_all(data).each do |obu|
        return parse(obu.payload) if obu.type.sequence_header?
      end
      nil
    end

    private def self.parse_color_config(br : BitReader, seq_profile : UInt8) : ColorConfig
      high_bitdepth = br.read_bool
      twelve_bit = false
      bit_depth = if seq_profile == 2_u8 && high_bitdepth
                    twelve_bit = br.read_bool
                    twelve_bit ? 12 : 10
                  else
                    high_bitdepth ? 10 : 8
                  end

      mono_chrome = seq_profile == 1_u8 ? false : br.read_bool
      color_description_present_flag = br.read_bool
      if color_description_present_flag
        color_primaries = br.read_bits(8).to_u8
        transfer_characteristics = br.read_bits(8).to_u8
        matrix_coefficients = br.read_bits(8).to_u8
      else
        color_primaries = 2_u8
        transfer_characteristics = 2_u8
        matrix_coefficients = 2_u8
      end

      if mono_chrome
        color_range = br.read_bool
        subsampling_x = 1_u8
        subsampling_y = 1_u8
        chroma_sample_position = 0_u8
        separate_uv_delta_q = false
      elsif color_primaries == 1_u8 && transfer_characteristics == 13_u8 && matrix_coefficients == 0_u8
        # CP_BT_709, TC_SRGB, MC_IDENTITY (sRGB)
        color_range = true
        subsampling_x = 0_u8
        subsampling_y = 0_u8
        chroma_sample_position = 0_u8
        separate_uv_delta_q = br.read_bool
      else
        color_range = br.read_bool
        if seq_profile == 0_u8
          subsampling_x = 1_u8
          subsampling_y = 1_u8
        elsif seq_profile == 1_u8
          subsampling_x = 0_u8
          subsampling_y = 0_u8
        else
          if bit_depth == 12
            subsampling_x = br.read_bits(1).to_u8
            subsampling_y = subsampling_x == 1_u8 ? br.read_bits(1).to_u8 : 0_u8
          else
            subsampling_x = 1_u8
            subsampling_y = 0_u8
          end
        end

        chroma_sample_position = if subsampling_x == 1_u8 && subsampling_y == 1_u8
                                   br.read_bits(2).to_u8
                                 else
                                   0_u8
                                 end
        separate_uv_delta_q = br.read_bool
      end

      ColorConfig.new(
        high_bitdepth: high_bitdepth,
        twelve_bit: twelve_bit,
        bit_depth: bit_depth,
        mono_chrome: mono_chrome,
        color_primaries: color_primaries,
        transfer_characteristics: transfer_characteristics,
        matrix_coefficients: matrix_coefficients,
        color_range: color_range,
        subsampling_x: subsampling_x,
        subsampling_y: subsampling_y,
        chroma_sample_position: chroma_sample_position,
        separate_uv_delta_q: separate_uv_delta_q,
      )
    end
  end
end
