module Kino::AV1
  # ISO BMFF / Matroska AV1 Codec Configuration Record (`av1C`).
  # Spec: AV1 Codec ISO Media File Format Binding v1.2.0.
  struct AV1C
    MARKER_VERSION = 0x81_u8

    getter version : UInt8
    getter seq_profile : UInt8
    getter seq_level_idx_0 : UInt8
    getter seq_tier_0 : UInt8
    getter? high_bitdepth : Bool
    getter? twelve_bit : Bool
    getter? monochrome : Bool
    getter chroma_subsampling_x : UInt8
    getter chroma_subsampling_y : UInt8
    getter chroma_sample_position : UInt8
    getter? initial_presentation_delay_present : Bool
    getter initial_presentation_delay_minus_one : UInt8
    getter config_obus : Bytes

    def initialize(
      *,
      @version : UInt8 = 1_u8,
      @seq_profile : UInt8 = 0_u8,
      @seq_level_idx_0 : UInt8 = 4_u8,
      @seq_tier_0 : UInt8 = 0_u8,
      @high_bitdepth : Bool = false,
      @twelve_bit : Bool = false,
      @monochrome : Bool = false,
      @chroma_subsampling_x : UInt8 = 1_u8,
      @chroma_subsampling_y : UInt8 = 1_u8,
      @chroma_sample_position : UInt8 = 0_u8,
      @initial_presentation_delay_present : Bool = false,
      @initial_presentation_delay_minus_one : UInt8 = 0_u8,
      @config_obus : Bytes = Bytes.empty,
    )
    end

    def bit_depth : Int32
      if @twelve_bit
        12
      elsif @high_bitdepth
        10
      else
        8
      end
    end

    # Extracts and parses the embedded `OBU_SEQUENCE_HEADER` from `config_obus`, if present.
    def sequence_header : SequenceHeader?
      return nil if @config_obus.empty?
      SequenceHeader.from_bitstream(@config_obus)
    end

    # Serializes this `AV1C` record into ISO BMFF / Matroska `av1C` box payload bytes.
    def to_bytes : Bytes
      buf = Bytes.new(4 + @config_obus.size)
      buf[0] = 0x80_u8 | (@version & 0x7F_u8)
      buf[1] = ((@seq_profile & 0x07_u8) << 5) | (@seq_level_idx_0 & 0x1F_u8)
      buf[2] = ((@seq_tier_0 & 0x01_u8) << 7) |
               (@high_bitdepth ? 0x40_u8 : 0_u8) |
               (@twelve_bit ? 0x20_u8 : 0_u8) |
               (@monochrome ? 0x10_u8 : 0_u8) |
               ((@chroma_subsampling_x & 0x01_u8) << 3) |
               ((@chroma_subsampling_y & 0x01_u8) << 2) |
               (@chroma_sample_position & 0x03_u8)
      buf[3] = if @initial_presentation_delay_present
                 0x10_u8 | (@initial_presentation_delay_minus_one & 0x0F_u8)
               else
                 0x00_u8
               end
      unless @config_obus.empty?
        buf[4, @config_obus.size].copy_from(@config_obus)
      end
      buf
    end

    # Parses an ISO BMFF / Matroska `av1C` box payload.
    def self.parse(data : Bytes) : AV1C
      raise Error.new("Truncated av1C box payload (need at least 4 bytes, got #{data.size})") if data.size < 4

      marker = (data[0] & 0x80_u8) != 0_u8
      version = data[0] & 0x7F_u8
      raise Error.new("Invalid av1C marker/version byte: 0x#{data[0].to_s(16)} (expected 0x81)") unless marker && version == 1_u8

      seq_profile = (data[1] >> 5) & 0x07_u8
      seq_level_idx_0 = data[1] & 0x1F_u8

      b2 = data[2]
      seq_tier_0 = (b2 >> 7) & 0x01_u8
      high_bitdepth = (b2 & 0x40_u8) != 0_u8
      twelve_bit = (b2 & 0x20_u8) != 0_u8
      monochrome = (b2 & 0x10_u8) != 0_u8
      chroma_subsampling_x = (b2 >> 3) & 0x01_u8
      chroma_subsampling_y = (b2 >> 2) & 0x01_u8
      chroma_sample_position = b2 & 0x03_u8

      b3 = data[3]
      initial_presentation_delay_present = (b3 & 0x10_u8) != 0_u8
      initial_presentation_delay_minus_one = initial_presentation_delay_present ? (b3 & 0x0F_u8) : 0_u8

      config_obus = data.size > 4 ? data[4, data.size - 4] : Bytes.empty

      new(
        version: version,
        seq_profile: seq_profile,
        seq_level_idx_0: seq_level_idx_0,
        seq_tier_0: seq_tier_0,
        high_bitdepth: high_bitdepth,
        twelve_bit: twelve_bit,
        monochrome: monochrome,
        chroma_subsampling_x: chroma_subsampling_x,
        chroma_subsampling_y: chroma_subsampling_y,
        chroma_sample_position: chroma_sample_position,
        initial_presentation_delay_present: initial_presentation_delay_present,
        initial_presentation_delay_minus_one: initial_presentation_delay_minus_one,
        config_obus: config_obus,
      )
    end

    # Synthesizes an `AV1C` record from a parsed `SequenceHeader` and optional raw `config_obus`.
    def self.from_sequence_header(seq : SequenceHeader, config_obus : Bytes = Bytes.empty) : AV1C
      cc = seq.color_config
      delay_present = seq.initial_display_delay_present_for_this_op[0]? || false
      delay_minus_one = delay_present ? (seq.initial_display_delay_minus_1[0]? || 0_u8) : 0_u8

      new(
        version: 1_u8,
        seq_profile: seq.seq_profile,
        seq_level_idx_0: seq.seq_level_idx_0,
        seq_tier_0: seq.seq_tier_0,
        high_bitdepth: cc.high_bitdepth?,
        twelve_bit: cc.twelve_bit?,
        monochrome: cc.mono_chrome?,
        chroma_subsampling_x: cc.subsampling_x,
        chroma_subsampling_y: cc.subsampling_y,
        chroma_sample_position: cc.chroma_sample_position,
        initial_presentation_delay_present: delay_present,
        initial_presentation_delay_minus_one: delay_minus_one,
        config_obus: config_obus,
      )
    end

    # Synthesizes an `AV1C` record directly from a raw `OBU_SEQUENCE_HEADER` `OBU`
    # (embedding the size-delimited sequence header OBU in `config_obus`).
    def self.from_sequence_header_obu(obu : OBU) : AV1C
      raise Error.new("Expected OBU_SEQUENCE_HEADER, got #{obu.type}") unless obu.type.sequence_header?
      seq = SequenceHeader.parse(obu.payload)
      from_sequence_header(seq, obu.to_bytes)
    end

    # Finds the first `OBU_SEQUENCE_HEADER` in an OBU stream and synthesizes an `AV1C` record.
    def self.from_bitstream(data : Bytes) : AV1C?
      OBU.parse_all(data).each do |obu|
        return from_sequence_header_obu(obu) if obu.type.sequence_header?
      end
      nil
    end
  end
end
