module Kino::AV1
  # AV1 Open Bitstream Unit types (AV1 Spec Section 6.2.2).
  enum OBUType : UInt8
    Reserved0            =  0
    SequenceHeader       =  1
    TemporalDelimiter    =  2
    FrameHeader          =  3
    TileGroup            =  4
    Metadata             =  5
    Frame                =  6
    RedundantFrameHeader =  7
    TileList             =  8
    Padding              = 15
  end

  # LEB128 decoding/encoding helpers per AV1 Spec Section 4.10.5.
  module LEB128
    MAX_BYTES = 8

    # Reads an unsigned LEB128 value from *data* starting at *offset*.
    # Returns `{value, bytes_read}`.
    def self.decode(data : Bytes, offset : Int32 = 0) : {UInt64, Int32}
      value = 0_u64
      i = 0
      while i < MAX_BYTES
        raise Error.new("Truncated LEB128 in AV1 OBU") if offset + i >= data.size
        byte = data[offset + i]
        value |= (byte & 0x7F_u8).to_u64 << (i * 7)
        i += 1
        if (byte & 0x80_u8) == 0_u8
          raise Error.new("LEB128 value exceeds 32-bit AV1 limit (#{value})") if value > UInt32::MAX.to_u64
          return {value, i}
        end
      end
      raise Error.new("LEB128 exceeds maximum #{MAX_BYTES} bytes")
    end

    # Encodes an unsigned integer into minimal LEB128 bytes.
    def self.encode(value : Int) : Bytes
      v = value.to_u64
      raise Error.new("LEB128 value exceeds 32-bit AV1 limit (#{v})") if v > UInt32::MAX.to_u64

      buf = IO::Memory.new(5)
      loop do
        byte = (v & 0x7F_u64).to_u8
        v >>= 7
        if v != 0_u64
          buf.write_byte(byte | 0x80_u8)
        else
          buf.write_byte(byte)
          break
        end
      end
      buf.to_slice
    end
  end

  # Represents a single parsed AV1 Open Bitstream Unit (OBU).
  struct OBU
    getter type : OBUType
    getter? extension_flag : Bool
    getter? has_size_field : Bool
    getter temporal_id : UInt8
    getter spatial_id : UInt8
    getter payload : Bytes
    getter raw : Bytes

    def initialize(
      @type : OBUType,
      @payload : Bytes,
      @raw : Bytes = Bytes.empty,
      *,
      @extension_flag : Bool = false,
      @has_size_field : Bool = true,
      @temporal_id : UInt8 = 0_u8,
      @spatial_id : UInt8 = 0_u8,
    )
    end

    # Returns raw OBU bytes guaranteed to include `obu_has_size_field = 1`
    # and the LEB128 payload size (required for `av1C` `configOBUs` and Annex-B/OBU streams).
    def to_bytes : Bytes
      return @raw if @has_size_field && !@raw.empty?
      OBU.build(@type, @payload,
        extension_flag: @extension_flag,
        has_size_field: true,
        temporal_id: @temporal_id,
        spatial_id: @spatial_id,
      )
    end

    # Serializes an OBU from its type and payload bytes.
    def self.build(
      type : OBUType,
      payload : Bytes,
      *,
      extension_flag : Bool = false,
      has_size_field : Bool = true,
      temporal_id : UInt8 = 0_u8,
      spatial_id : UInt8 = 0_u8,
    ) : Bytes
      header = ((type.value & 0x0F_u8) << 3) |
               (extension_flag ? 0x04_u8 : 0_u8) |
               (has_size_field ? 0x02_u8 : 0_u8)

      size_bytes = has_size_field ? LEB128.encode(payload.size) : Bytes.empty
      ext_len = extension_flag ? 1 : 0
      buf = Bytes.new(1 + ext_len + size_bytes.size + payload.size)
      pos = 0
      buf[pos] = header
      pos += 1
      if extension_flag
        buf[pos] = ((temporal_id & 0x07_u8) << 5) | ((spatial_id & 0x03_u8) << 3)
        pos += 1
      end
      unless size_bytes.empty?
        buf[pos, size_bytes.size].copy_from(size_bytes)
        pos += size_bytes.size
      end
      unless payload.empty?
        buf[pos, payload.size].copy_from(payload)
      end
      buf
    end

    # Parses a single OBU from *data* at *offset*. Returns `{obu, next_offset}`.
    def self.parse_one(data : Bytes, offset : Int32 = 0) : {OBU, Int32}
      raise Error.new("Truncated AV1 OBU header") if offset >= data.size

      start = offset
      header = data[offset]
      offset += 1

      forbidden_bit = (header & 0x80_u8) != 0_u8
      raise Error.new("Invalid AV1 OBU: obu_forbidden_bit is set") if forbidden_bit

      raw_type = (header >> 3) & 0x0F_u8
      obu_type = OBUType.from_value?(raw_type) || raise Error.new("Unknown AV1 OBU type: #{raw_type}")

      extension_flag = (header & 0x04_u8) != 0_u8
      has_size_field = (header & 0x02_u8) != 0_u8

      temporal_id = 0_u8
      spatial_id = 0_u8
      if extension_flag
        raise Error.new("Truncated AV1 OBU extension header") if offset >= data.size
        ext = data[offset]
        offset += 1
        temporal_id = (ext >> 5) & 0x07_u8
        spatial_id = (ext >> 3) & 0x03_u8
      end

      payload_size = if has_size_field
                       sz, leb_len = LEB128.decode(data, offset)
                       offset += leb_len
                       sz.to_i32
                     else
                       data.size - offset
                     end

      if payload_size < 0 || offset + payload_size > data.size
        raise Error.new("Truncated AV1 OBU payload (need #{payload_size} bytes, have #{data.size - offset})")
      end

      payload = data[offset, payload_size]
      next_offset = offset + payload_size
      raw = data[start, next_offset - start]

      obu = OBU.new(
        obu_type,
        payload,
        raw,
        extension_flag: extension_flag,
        has_size_field: has_size_field,
        temporal_id: temporal_id,
        spatial_id: spatial_id,
      )
      {obu, next_offset}
    end

    # Splits an AV1 temporal unit (or OBU byte stream) into an array of `OBU`s.
    def self.parse_all(data : Bytes) : Array(OBU)
      obus = [] of OBU
      offset = 0
      while offset < data.size
        obu, offset = parse_one(data, offset)
        obus << obu
      end
      obus
    end

    # Returns `true` if the given OBU array represents a keyframe temporal unit.
    def self.keyframe?(obus : Array(OBU), sequence_header : SequenceHeader? = nil) : Bool
      seq = sequence_header
      if seq.nil?
        if seq_obu = obus.find(&.type.sequence_header?)
          seq = SequenceHeader.parse(seq_obu.payload)
        end
      end

      obus.each do |obu|
        if obu.type.frame? || obu.type.frame_header?
          fh = FrameHeader.parse(obu.payload, seq)
          return true if fh.keyframe?
        end
      end
      false
    end

    # Returns `true` if the raw OBU temporal unit *data* contains a keyframe.
    def self.keyframe?(data : Bytes, sequence_header : SequenceHeader? = nil) : Bool
      return false if data.empty?
      keyframe?(parse_all(data), sequence_header)
    end
  end
end
