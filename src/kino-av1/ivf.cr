module Kino::AV1
  # Duck IVF (`DKIF`) stream reader and writer for `AV01` bitstreams.
  module IVF
    SIGNATURE   = "DKIF"
    FOURCC_AV01 = "AV01"
    HEADER_SIZE = 32

    struct Header
      getter version : UInt16
      getter header_size : UInt16
      getter fourcc : String
      getter width : UInt16
      getter height : UInt16
      getter timebase_den : UInt32
      getter timebase_num : UInt32
      getter frame_count : UInt32

      def initialize(
        @width : UInt16,
        @height : UInt16,
        *,
        @fourcc : String = FOURCC_AV01,
        @timebase_den : UInt32 = 30_u32,
        @timebase_num : UInt32 = 1_u32,
        @frame_count : UInt32 = 0_u32,
        @version : UInt16 = 0_u16,
        @header_size : UInt16 = HEADER_SIZE.to_u16,
      )
      end

      def fps : Float64
        return 0.0 if @timebase_num == 0_u32
        @timebase_den.to_f64 / @timebase_num.to_f64
      end

      def to_bytes : Bytes
        raise Error.new("IVF fourcc must be 4 bytes") unless @fourcc.bytesize == 4
        buf = Bytes.new(HEADER_SIZE)
        buf[0, 4].copy_from(SIGNATURE.to_slice)
        IO::ByteFormat::LittleEndian.encode(@version, buf[4, 2])
        IO::ByteFormat::LittleEndian.encode(@header_size, buf[6, 2])
        buf[8, 4].copy_from(@fourcc.to_slice)
        IO::ByteFormat::LittleEndian.encode(@width, buf[12, 2])
        IO::ByteFormat::LittleEndian.encode(@height, buf[14, 2])
        IO::ByteFormat::LittleEndian.encode(@timebase_den, buf[16, 4])
        IO::ByteFormat::LittleEndian.encode(@timebase_num, buf[20, 4])
        IO::ByteFormat::LittleEndian.encode(@frame_count, buf[24, 4])
        IO::ByteFormat::LittleEndian.encode(0_u32, buf[28, 4])
        buf
      end

      def self.parse(data : Bytes) : Header
        raise Error.new("Truncated IVF header (need #{HEADER_SIZE} bytes, got #{data.size})") if data.size < HEADER_SIZE
        sig = String.new(data[0, 4])
        raise Error.new("Invalid IVF signature: #{sig.inspect}") unless sig == SIGNATURE

        version = IO::ByteFormat::LittleEndian.decode(UInt16, data[4, 2])
        header_size = IO::ByteFormat::LittleEndian.decode(UInt16, data[6, 2])
        fourcc = String.new(data[8, 4])
        width = IO::ByteFormat::LittleEndian.decode(UInt16, data[12, 2])
        height = IO::ByteFormat::LittleEndian.decode(UInt16, data[14, 2])
        timebase_den = IO::ByteFormat::LittleEndian.decode(UInt32, data[16, 4])
        timebase_num = IO::ByteFormat::LittleEndian.decode(UInt32, data[20, 4])
        frame_count = IO::ByteFormat::LittleEndian.decode(UInt32, data[24, 4])

        new(
          width,
          height,
          fourcc: fourcc,
          timebase_den: timebase_den,
          timebase_num: timebase_num,
          frame_count: frame_count,
          version: version,
          header_size: header_size,
        )
      end
    end

    struct Frame
      getter pts : UInt64
      getter data : Bytes

      def initialize(@pts : UInt64, @data : Bytes)
      end

      def pts_seconds(header : Header) : Float64
        return 0.0 if header.timebase_den == 0_u32
        @pts.to_f64 * header.timebase_num.to_f64 / header.timebase_den.to_f64
      end
    end

    class Reader
      getter header : Header

      @io : IO

      def initialize(@io : IO)
        hdr_bytes = Bytes.new(HEADER_SIZE)
        read_exact(hdr_bytes)
        @header = Header.parse(hdr_bytes)
        if @header.header_size > HEADER_SIZE
          skip_len = @header.header_size.to_i32 - HEADER_SIZE
          @io.skip(skip_len)
        end
      end

      def self.new(data : Bytes)
        new(IO::Memory.new(data, false))
      end

      def next_frame : Frame?
        frame_hdr = Bytes.new(12)
        bytes_read = @io.read_fully?(frame_hdr)
        return nil unless bytes_read

        frame_size = IO::ByteFormat::LittleEndian.decode(UInt32, frame_hdr[0, 4]).to_i32
        pts = IO::ByteFormat::LittleEndian.decode(UInt64, frame_hdr[4, 8])

        payload = Bytes.new(frame_size)
        read_exact(payload) if frame_size > 0
        Frame.new(pts, payload)
      end

      def each_frame(& : Frame ->) : Nil
        while frame = next_frame
          yield frame
        end
      end

      def read_all : Array(Frame)
        frames = [] of Frame
        each_frame { |f| frames << f }
        frames
      end

      private def read_exact(buf : Bytes) : Nil
        unless @io.read_fully?(buf)
          raise Error.new("Unexpected EOF reading IVF stream")
        end
      end
    end

    class Writer
      getter header : Header
      getter frames_written : UInt32 = 0_u32
      getter? finished : Bool = false

      @io : IO
      @header_pos : Int64?

      def initialize(
        @io : IO,
        width : Int32,
        height : Int32,
        *,
        fourcc : String = FOURCC_AV01,
        timebase_den : UInt32 = 30_u32,
        timebase_num : UInt32 = 1_u32,
        frame_count : UInt32 = 0_u32,
      )
        @header = Header.new(
          width.to_u16,
          height.to_u16,
          fourcc: fourcc,
          timebase_den: timebase_den,
          timebase_num: timebase_num,
          frame_count: frame_count,
        )
        @header_pos = @io.responds_to?(:pos) ? @io.pos.to_i64 : nil
        @io.write(@header.to_bytes)
      end

      def self.open(*args, **kwargs, &)
        writer = new(*args, **kwargs)
        result = yield writer
        writer.finish
        result
      end

      def write_frame(data : Bytes, pts : UInt64 = @frames_written.to_u64) : Nil
        hdr = Bytes.new(12)
        IO::ByteFormat::LittleEndian.encode(data.size.to_u32, hdr[0, 4])
        IO::ByteFormat::LittleEndian.encode(pts, hdr[4, 8])
        @io.write(hdr)
        @io.write(data) unless data.empty?
        @frames_written += 1_u32
      end

      def finish : Nil
        return if @finished
        @finished = true
        if pos = @header_pos
          io = @io
          if io.responds_to?(:pos=)
            end_pos = io.pos
            io.pos = pos + 24
            count_bytes = Bytes.new(4)
            IO::ByteFormat::LittleEndian.encode(@frames_written, count_bytes)
            io.write(count_bytes)
            io.pos = end_pos
          end
        end
      end
    end

    # Convenience helper to serialize an array of frames to IVF bytes.
    def self.write(
      frames : Array(Frame),
      width : Int32,
      height : Int32,
      *,
      fourcc : String = FOURCC_AV01,
      timebase_den : UInt32 = 30_u32,
      timebase_num : UInt32 = 1_u32,
    ) : Bytes
      io = IO::Memory.new
      writer = Writer.new(
        io,
        width,
        height,
        fourcc: fourcc,
        timebase_den: timebase_den,
        timebase_num: timebase_num,
        frame_count: frames.size.to_u32,
      )
      frames.each { |f| writer.write_frame(f.data, f.pts) }
      writer.finish
      io.to_slice
    end
  end
end
