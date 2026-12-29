module Kino::AV1
  # AV1 frame types (AV1 Spec Section 6.8.2).
  enum FrameType : UInt8
    KeyFrame       = 0
    InterFrame     = 1
    IntraOnlyFrame = 2
    SwitchFrame    = 3
  end

  # Lightweight parser for the leading uncompressed header fields of
  # `OBU_FRAME` and `OBU_FRAME_HEADER` (AV1 Spec Section 5.9.2).
  struct FrameHeader
    getter frame_type : FrameType
    getter? show_existing_frame : Bool
    getter frame_to_show_map_idx : UInt8
    getter? show_frame : Bool
    getter? showable_frame : Bool

    def initialize(
      *,
      @frame_type : FrameType,
      @show_existing_frame : Bool = false,
      @frame_to_show_map_idx : UInt8 = 0_u8,
      @show_frame : Bool = true,
      @showable_frame : Bool = false,
    )
    end

    def keyframe? : Bool
      !@show_existing_frame && @frame_type.key_frame?
    end

    def intra_only? : Bool
      !@show_existing_frame && (@frame_type.key_frame? || @frame_type.intra_only_frame?)
    end

    # Parses the leading fields of an `OBU_FRAME` or `OBU_FRAME_HEADER` payload.
    def self.parse(payload : Bytes, sequence_header : SequenceHeader? = nil) : FrameHeader
      if sequence_header && sequence_header.reduced_still_picture_header?
        return new(
          frame_type: FrameType::KeyFrame,
          show_existing_frame: false,
          show_frame: true,
          showable_frame: false,
        )
      end

      raise Error.new("Empty AV1 frame header payload") if payload.empty?

      br = BitReader.new(payload)
      show_existing_frame = br.read_bool
      if show_existing_frame
        idx = br.read_bits(3).to_u8
        return new(
          frame_type: FrameType::InterFrame,
          show_existing_frame: true,
          frame_to_show_map_idx: idx,
          show_frame: true,
          showable_frame: false,
        )
      end

      frame_type = FrameType.from_value(br.read_bits(2).to_u8)
      show_frame = br.read_bool
      showable_frame = if show_frame
                         frame_type != FrameType::KeyFrame
                       elsif br.bits_remaining >= 1
                         br.read_bool
                       else
                         false
                       end

      new(
        frame_type: frame_type,
        show_existing_frame: false,
        show_frame: show_frame,
        showable_frame: showable_frame,
      )
    end
  end
end
