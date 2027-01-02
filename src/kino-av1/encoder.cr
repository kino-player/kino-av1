module Kino::AV1
  # Unified hardware-priority AV1 Profile 0 video encoder.
  #
  # Prefers `Kino::HW::VideoEncoder` (`av01`) when `hardware: true` and hardware
  # AV1 encoding is supported on the current system, falling back cleanly to the
  # pure-Crystal `Kino::AV1::SoftwareEncoder`.
  class Encoder
    alias EncodedSample = Kino::HW::VideoEncoder::EncodedSample

    getter width : Int32
    getter height : Int32
    getter fps : Int32
    getter bitrate : Int32
    getter? hardware_accelerated : Bool = false
    getter? closed : Bool = false

    @hw_encoder : Kino::HW::VideoEncoder? = nil
    @sw_encoder : SoftwareEncoder? = nil

    def initialize(
      @width : Int32,
      @height : Int32,
      *,
      @fps : Int32 = 30,
      @bitrate : Int32 = 2_000_000,
      hardware : Bool = true,
      qindex : Int32 = 40,
    )
      if hardware && Kino::HW.encode_supported?("av01")
        begin
          @hw_encoder = Kino::HW::VideoEncoder.new(@width, @height, fps: @fps, bitrate: @bitrate, codec: "av01")
          @hardware_accelerated = true
          return
        rescue Kino::Video::Error
          @hw_encoder = nil
          @hardware_accelerated = false
        end
      end

      @sw_encoder = SoftwareEncoder.new(@width, @height, fps: @fps, bitrate: @bitrate, qindex: qindex)
      @hardware_accelerated = false
    end

    def self.open(*args, **kwargs, &)
      encoder = new(*args, **kwargs)
      begin
        yield encoder
      ensure
        encoder.close
      end
    end

    def av1c_config : Bytes
      if hw = @hw_encoder
        hw.av1c_config
      elsif sw = @sw_encoder
        sw.av1c_config
      else
        Bytes.empty
      end
    end

    def encode_frame(frame : Kino::Video::Frame) : Array(EncodedSample)
      raise Error.new("AV1 Encoder is closed") if @closed

      if hw = @hw_encoder
        hw.encode_frame(frame)
      elsif sw = @sw_encoder
        sw.encode_frame(frame)
      else
        raise Error.new("AV1 Encoder has no active backend")
      end
    end

    def close : Nil
      return if @closed
      @closed = true
      if hw = @hw_encoder
        hw.close
        @hw_encoder = nil
      end
      if sw = @sw_encoder
        sw.close
        @sw_encoder = nil
      end
    end

    def finalize
      close
    end
  end
end
