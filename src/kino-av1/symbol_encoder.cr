module Kino::AV1
  # AV1 Multi-Symbol Arithmetic / EC Range Encoder (AV1 Spec Section 8.2).
  #
  # Exact inverse of `Kino::AV1::SymbolDecoder` using 15-bit range coding with
  # `EC_PROB_SHIFT = 6`, `EC_MIN_PROB = 4`, inverted Q15 CDFs (`icdf[i] = 32768 - cdf[i]`),
  # carry propagation, and final trailing-1-bit flush.
  class SymbolEncoder
    EC_PROB_SHIFT =     6
    EC_MIN_PROB   = 4_u32

    @low : UInt32
    @rng : UInt32
    @cnt : Int32
    @precarry : Array(UInt16)
    @allow_update_cdf : Bool

    def initialize(disable_cdf_update : Bool = true, initial_capacity : Int32 = 4096)
      @low = 0_u32
      @rng = 0x8000_u32
      @cnt = -9
      @precarry = Array(UInt16).new(initial_capacity)
      @allow_update_cdf = !disable_cdf_update
    end

    def reset(disable_cdf_update : Bool = @allow_update_cdf ? false : true) : Nil
      @low = 0_u32
      @rng = 0x8000_u32
      @cnt = -9
      @precarry.clear
      @allow_update_cdf = !disable_cdf_update
    end

    @[AlwaysInline]
    private def normalize(low : UInt32, rng : UInt32) : Nil
      d = 15 - (31 - rng.leading_zeros_count.to_i32)
      c = @cnt
      s = c + d
      if s >= 0
        c += 16
        m = (1_u32 << c) - 1_u32
        if s >= 8
          @precarry << (low >> c).to_u16
          low &= m
          c -= 8
          m >>= 8
        end
        @precarry << (low >> c).to_u16
        s = c + d - 24
        low &= m
      end
      @low = low << d
      @rng = rng << d
      @cnt = s
    end

    # Encodes a symbol `val` in `0..n_symbols` using inverted Q15 `cdf` (length >= n_symbols + 1).
    # `n_symbols` is `N - 1` (max symbol value, matching `SymbolDecoder#read_symbol`).
    def write_symbol(val : Int32, cdf : Slice(UInt16), n_symbols : Int32) : Nil
      r = @rng >> 8
      ptr = cdf.to_unsafe

      u = if val == 0
            @rng
          else
            ((r * (ptr[val - 1].to_u32 >> EC_PROB_SHIFT)) >> (7 - EC_PROB_SHIFT)) +
              EC_MIN_PROB * (n_symbols - (val - 1)).to_u32
          end

      v = if val == n_symbols
            0_u32
          else
            ((r * (ptr[val].to_u32 >> EC_PROB_SHIFT)) >> (7 - EC_PROB_SHIFT)) +
              EC_MIN_PROB * (n_symbols - val).to_u32
          end

      normalize(@low + (@rng - u), u - v)

      if @allow_update_cdf
        count = ptr[n_symbols].to_u32
        rate = 4 + (count >> 4).to_i32 + (n_symbols > 2 ? 1 : 0)
        i = 0
        while i < val
          ptr[i] = (ptr[i].to_u32 + ((32768_u32 - ptr[i].to_u32) >> rate)).to_u16
          i += 1
        end
        while i < n_symbols
          ptr[i] = (ptr[i].to_u32 - (ptr[i].to_u32 >> rate)).to_u16
          i += 1
        end
        ptr[n_symbols] = (count + (count < 32_u32 ? 1_u32 : 0_u32)).to_u16
      end
    end

    # Encodes a binary symbol (0 or 1) with adaptive 2-entry CDF `[icdf, count]`.
    def write_bool_adapt(bit : Int32, cdf : Slice(UInt16)) : Nil
      ptr = cdf.to_unsafe
      write_bool_prob(bit, ptr[0].to_u32)
      if @allow_update_cdf
        count = ptr[1].to_u32
        rate = 4 + (count >> 4).to_i32
        if bit != 0
          ptr[0] = (ptr[0].to_u32 + ((32768_u32 - ptr[0].to_u32) >> rate)).to_u16
        else
          ptr[0] = (ptr[0].to_u32 - (ptr[0].to_u32 >> rate)).to_u16
        end
        ptr[1] = (count + (count < 32_u32 ? 1_u32 : 0_u32)).to_u16
      end
    end

    # Encodes a single boolean with fixed inverted probability `f` (Q15).
    @[AlwaysInline]
    def write_bool_prob(bit : Int32, f : UInt32) : Nil
      r = @rng
      v = ((r >> 8) * (f >> EC_PROB_SHIFT) >> (7 - EC_PROB_SHIFT)) + EC_MIN_PROB
      if bit == 0
        normalize(@low, r - v)
      else
        normalize(@low + (r - v), v)
      end
    end

    # Encodes an equiprobable bit (0 or 1) — inverse of `SymbolDecoder#read_bool`.
    @[AlwaysInline]
    def write_bool(bit : Int32) : Nil
      r = @rng
      v = ((r >> 8) << 7) + EC_MIN_PROB
      if bit == 0
        normalize(@low, r - v)
      else
        normalize(@low + (r - v), v)
      end
    end

    # Encodes an `n`-bit unsigned literal using equiprobable bits.
    def write_literal(val : Int32, n : Int32) : Nil
      (n - 1).downto(0) do |shift|
        write_bool((val >> shift) & 1)
      end
    end

    # Encodes an AV1 non-symmetric unsigned integer in `0...n` using equiprobable bits.
    def write_ns(val : Int32, n : Int32) : Nil
      return if n <= 1
      w = n.bit_length
      m = (1 << w) - n
      if val < m
        write_literal(val, w - 1)
      else
        v = val + m
        write_literal(v >> 1, w - 1)
        write_bool(v & 1)
      end
    end

    # Encodes an AV1 unsigned Exp-Golomb value — inverse of `SymbolDecoder#read_golomb`.
    def write_golomb(val : Int32) : Nil
      if val == 0
        write_bool(1)
        return
      end
      v = val + 1
      length = v.bit_length - 1
      length.times { write_bool(0) }
      write_bool(1)
      write_literal(v - (1 << length), length)
    end

    # Flushes the range coder, propagates carries, and returns the finalized tile bytes
    # terminated with a trailing `1` bit + `0` padding bits per AV1 Spec Section 8.2.
    def finish : Bytes
      m = 0x3FFF_u32
      e = ((@low + m) & ~m) | (m + 1_u32)
      s = @cnt + 10
      c = @cnt + 16

      while s > 0
        @precarry << (e >> c).to_u16
        e &= (1_u32 << c) - 1_u32
        c -= 8
        s -= 8
      end

      len = @precarry.size
      out = Bytes.new(len)
      carry = 0_u16
      (len - 1).downto(0) do |i|
        val = @precarry[i] + carry
        out[i] = (val & 0xFF_u16).to_u8
        carry = val >> 8
      end
      out
    end
  end
end
