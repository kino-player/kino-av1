module Kino::AV1
  # MSB-first bit reader for AV1 OBU bitstreams.
  class BitReader
    getter data : Bytes
    getter bit_pos : Int32

    def initialize(@data : Bytes, @bit_pos : Int32 = 0)
    end

    def total_bits : Int32
      @data.size * 8
    end

    def bits_remaining : Int32
      total_bits - @bit_pos
    end

    def read_bit : UInt32
      raise Error.new("Unexpected end of AV1 bitstream") if @bit_pos >= total_bits
      byte_idx = @bit_pos >> 3
      bit_idx = 7 - (@bit_pos & 7)
      @bit_pos += 1
      ((@data[byte_idx] >> bit_idx) & 1_u8).to_u32
    end

    def read_bool : Bool
      read_bit != 0_u32
    end

    def read_bits(n : Int32) : UInt32
      raise ArgumentError.new("Bit count must be in 0..32 (got #{n})") unless 0 <= n <= 32
      return 0_u32 if n == 0
      raise Error.new("Unexpected end of AV1 bitstream (need #{n} bits, have #{bits_remaining})") if n > bits_remaining

      value = 0_u32
      remaining = n
      while remaining > 0
        byte_idx = @bit_pos >> 3
        bit_offset = @bit_pos & 7
        avail = 8 - bit_offset
        take = remaining < avail ? remaining : avail
        shift = avail - take
        mask = ((1_u32 << take) - 1_u32).to_u8
        chunk = ((@data[byte_idx] >> shift) & mask).to_u32
        value = (value << take) | chunk
        @bit_pos += take
        remaining -= take
      end
      value
    end

    def read_bits64(n : Int32) : UInt64
      raise ArgumentError.new("Bit count must be in 0..64 (got #{n})") unless 0 <= n <= 64
      return 0_u64 if n == 0
      if n <= 32
        return read_bits(n).to_u64
      end
      high = read_bits(n - 32).to_u64
      low = read_bits(32).to_u64
      (high << 32) | low
    end

    # AV1 Spec Section 4.10.3: uvlc()
    def read_uvlc : UInt32
      leading_zeros = 0
      loop do
        done = read_bool
        break if done
        leading_zeros += 1
        raise Error.new("Invalid uvlc: too many leading zeros") if leading_zeros > 32
      end
      return UInt32::MAX if leading_zeros >= 32
      value = read_bits(leading_zeros)
      value + ((1_u32 << leading_zeros) - 1_u32)
    end

    def skip_bits(n : Int32) : Nil
      raise Error.new("Unexpected end of AV1 bitstream") if n < 0 || n > bits_remaining
      @bit_pos += n
    end

    def byte_align : Nil
      rem = @bit_pos & 7
      @bit_pos += (8 - rem) if rem != 0
    end

    def byte_pos : Int32
      @bit_pos >> 3
    end

    # AV1 Spec Section 4.10.6: su(n) — signed integer using n bits.
    def read_su(n : Int32) : Int32
      value = read_bits(n).to_i32
      sign_mask = 1 << (n - 1)
      (value & sign_mask) != 0 ? (value - (sign_mask << 1)) : value
    end

    # AV1 Spec Section 4.10.7: ns(n) — non-symmetric unsigned integer in 0...n.
    def read_ns(n : Int32) : UInt32
      return 0_u32 if n <= 1
      w = (n.bit_length)
      m = (1 << w) - n
      v = read_bits(w - 1)
      return v if v < m.to_u32
      extra_bit = read_bit
      (v << 1) - m.to_u32 + extra_bit
    end

    # AV1 Spec Section 4.10.4: le(n) — little-endian unsigned integer of n bytes.
    def read_le(n : Int32) : UInt32
      t = 0_u32
      n.times do |i|
        byte = read_bits(8)
        t |= (byte << (i * 8))
      end
      t
    end
  end
end
