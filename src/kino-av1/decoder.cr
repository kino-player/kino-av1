module Kino::AV1
  # Hardware-accelerated AV1 video decoder backed by `Kino::HW::VideoDecoder` (`av01`).
  #
  # Automatically extracts `SequenceHeader` metadata and synthesizes an `av1C`
  # configuration record + dimensions from incoming OBU packets when `codec_config`
  # is not provided upfront.
  class Decoder
    getter width : Int32
    getter height : Int32
    getter profile : Int32 = 0
    getter bit_depth : Int32 = 8
    getter sequence_header : SequenceHeader? = nil
    getter codec_config : Bytes
    getter? closed : Bool = false

    @hardware : Bool
    @hw_decoder : Kino::HW::VideoDecoder? = nil
    @sw_decoder : SoftwareDecoder? = nil

    def initialize(
      codec_config : Bytes = Bytes.empty,
      *,
      @width : Int32 = 0,
      @height : Int32 = 0,
      @hardware : Bool = true,
    )
      @codec_config = codec_config
      parse_initial_config! unless codec_config.empty?
      try_open_hw_decoder! if ready_for_hw_decoder?
    end

    def self.open(*args, **kwargs, &)
      decoder = new(*args, **kwargs)
      begin
        yield decoder
      ensure
        decoder.close
      end
    end

    def hardware_active? : Bool
      !@hw_decoder.nil?
    end

    def decode_packet(
      data : Bytes,
      *,
      pts : Float64 = 0.0,
      duration : Float64 = 0.0,
      index : Int32 = 0,
      keyframe : Bool? = nil,
    ) : Kino::Video::Frame?
      raise Error.new("AV1 Decoder is closed") if @closed
      return nil if data.empty?

      obus = OBU.parse_all(data)
      extract_sequence_header!(obus)

      is_keyframe = keyframe.nil? ? OBU.keyframe?(obus, @sequence_header) : keyframe

      if use_hardware?
        ensure_hw_decoder!
        hw = @hw_decoder
        raise Error.new("AV1 hardware decoding is unavailable") unless hw
        begin
          return hw.decode_sample(data, pts: pts, duration: duration, index: index, keyframe: is_keyframe)
        rescue ex : Kino::Video::Error
          raise Error.new("AV1 hardware decode failed: #{ex.message}", cause: ex)
        end
      end

      sw = ensure_sw_decoder!
      sw.decode_obus(obus, pts: pts, duration: duration, index: index, keyframe: is_keyframe)
    end

    def reset : Nil
      raise Error.new("AV1 Decoder is closed") if @closed
      close_hw_decoder!
      @sw_decoder.try(&.reset)
      try_open_hw_decoder! if ready_for_hw_decoder?
    end

    def close : Nil
      return if @closed
      @closed = true
      close_hw_decoder!
      @sw_decoder = nil
    end

    def finalize
      close
    end

    private def parse_initial_config! : Nil
      av1c = AV1C.parse(@codec_config)
      @profile = av1c.seq_profile.to_i32
      @bit_depth = av1c.bit_depth
      if seq = av1c.sequence_header
        apply_sequence_header!(seq)
      end
    end

    private def extract_sequence_header!(obus : Array(OBU)) : Nil
      seq_obu = obus.find(&.type.sequence_header?)
      return unless seq_obu

      seq = SequenceHeader.parse(seq_obu.payload)
      dims_changed = @width > 0 && @height > 0 && (seq.max_frame_width != @width || seq.max_frame_height != @height)
      apply_sequence_header!(seq)

      if @codec_config.empty? || dims_changed
        @codec_config = AV1C.from_sequence_header(seq, seq_obu.to_bytes).to_bytes
        close_hw_decoder! if dims_changed
      end
    end

    private def apply_sequence_header!(seq : SequenceHeader) : Nil
      @sequence_header = seq
      @profile = seq.seq_profile.to_i32
      @bit_depth = seq.bit_depth
      @width = seq.max_frame_width if @width <= 0 || @width != seq.max_frame_width
      @height = seq.max_frame_height if @height <= 0 || @height != seq.max_frame_height
    end

    private def use_hardware? : Bool
      @hardware && Kino::HW.decode_supported?("av01")
    end

    private def ensure_sw_decoder! : SoftwareDecoder
      if sw = @sw_decoder
        return sw
      end
      @sw_decoder = SoftwareDecoder.new(@sequence_header)
    end

    private def ready_for_hw_decoder? : Bool
      @hardware && !@codec_config.empty? && @width > 0 && @height > 0 && Kino::HW.decode_supported?("av01")
    end

    private def try_open_hw_decoder! : Nil
      return if @hw_decoder
      @hw_decoder = Kino::HW::VideoDecoder.new("av01", @codec_config, width: @width, height: @height)
    rescue ex : Kino::Video::Error
      raise Error.new("Failed to initialize AV1 hardware decoder: #{ex.message}", cause: ex)
    end

    private def ensure_hw_decoder! : Nil
      return if @hw_decoder

      unless @hardware
        raise Error.new("AV1 decoding requires hardware acceleration (hardware: false was specified and no software AV1 decoder is available)")
      end

      unless Kino::HW.decode_supported?("av01")
        raise Error.new("AV1 hardware decoding is not supported on this system (#{Kino::HW.backend_name})")
      end

      unless @width > 0 && @height > 0
        raise Error.new("AV1 decoder cannot initialize: missing Sequence Header / video dimensions")
      end

      try_open_hw_decoder!
    end

    private def close_hw_decoder! : Nil
      if hw = @hw_decoder
        hw.close
        @hw_decoder = nil
      end
    end
  end
end
