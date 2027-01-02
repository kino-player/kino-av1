module Kino::AV1
  # AV1 Multi-Symbol Arithmetic / EC Range Decoder (AV1 Spec Section 8.2).
  #
  # Uses 64-bit refill window and inverted Q15 CDFs (`icdf[i] = 32768 - cdf[i]`,
  # with `icdf[n_symbols]` storing the adaptation count in `0..32`, since `count >> 6 == 0`).
  class SymbolDecoder
    EC_PROB_SHIFT =     6
    EC_MIN_PROB   = 4_u32
    EC_WIN_SIZE   =    64

    @data : Bytes
    @pos : Int32
    @dif : UInt64
    @rng : UInt32
    @cnt : Int32
    @allow_update_cdf : Bool

    def initialize(@data : Bytes, disable_cdf_update : Bool = false)
      @pos = 0
      @dif = 0_u64
      @rng = 0x8000_u32
      @cnt = -15
      @allow_update_cdf = !disable_cdf_update
      refill
    end

    def bytes_consumed : Int32
      @pos
    end

    @[AlwaysInline]
    private def refill : Nil
      c = EC_WIN_SIZE - @cnt - 24
      dif = @dif
      pos = @pos
      len = @data.size
      ptr = @data.to_unsafe
      while c >= 0
        if pos >= len
          dif |= ~((~0xFF_u64) << c)
          break
        end
        dif |= (ptr[pos].to_u64 ^ 0xFF_u64) << c
        pos += 1
        c -= 8
      end
      @dif = dif
      @cnt = EC_WIN_SIZE - c - 24
      @pos = pos
    end

    @[AlwaysInline]
    private def norm(dif : UInt64, rng : UInt32) : Nil
      d = 15 - (31 - rng.leading_zeros_count.to_i32)
      @dif = @pos >= @data.size ? ((dif << d) | ((1_u64 << d) - 1_u64)) : (dif << d)
      @rng = rng << d
      @cnt -= d
      refill if @cnt < 0 && @pos < @data.size
    end

    # Decodes a symbol in `0..n_symbols` using inverted Q15 `cdf` (length >= n_symbols + 1).
    # `n_symbols` is `N - 1` (max symbol value, e.g. 1 for binary, 15 for 16-symbol alphabet).
    def read_symbol(cdf : Slice(UInt16), n_symbols : Int32) : Int32
      c = (@dif >> (EC_WIN_SIZE - 16)).to_u32
      r = @rng >> 8
      v = @rng
      u = v
      val = -1
      ptr = cdf.to_unsafe

      loop do
        val += 1
        u = v
        v = (r * (ptr[val].to_u32 >> EC_PROB_SHIFT)) >> (7 - EC_PROB_SHIFT)
        v += EC_MIN_PROB * (n_symbols - val).to_u32
        break unless c < v
      end

      norm(@dif - (v.to_u64 << (EC_WIN_SIZE - 16)), u - v)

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

      val
    end

    # Decodes a binary symbol (0 or 1) with adaptive 2-entry CDF `[icdf, count]`.
    def read_bool_adapt(cdf : Slice(UInt16)) : Int32
      ptr = cdf.to_unsafe
      bit = read_bool_prob(ptr[0].to_u32)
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
      bit
    end

    # Decodes a single boolean with fixed inverted probability `f` (Q15).
    @[AlwaysInline]
    def read_bool_prob(f : UInt32) : Int32
      r = @rng
      dif = @dif
      v = ((r >> 8) * (f >> EC_PROB_SHIFT) >> (7 - EC_PROB_SHIFT)) + EC_MIN_PROB
      vw = v.to_u64 << (EC_WIN_SIZE - 16)
      if dif >= vw
        norm(dif - vw, r - v)
        0
      else
        norm(dif, v)
        1
      end
    end

    # Decodes an equiprobable bit (0 or 1) — AV1 Spec `read_bool()`.
    @[AlwaysInline]
    def read_bool : Int32
      r = @rng
      dif = @dif
      v = ((r >> 8) << 7) + EC_MIN_PROB
      vw = v.to_u64 << (EC_WIN_SIZE - 16)
      if dif >= vw
        norm(dif - vw, r - v)
        0
      else
        norm(dif, v)
        1
      end
    end

    # Decodes an `n`-bit unsigned literal using equiprobable bits — AV1 Spec `read_literal(n)`.
    def read_literal(n : Int32) : Int32
      v = 0
      n.times do
        v = (v << 1) | read_bool
      end
      v
    end

    # Decodes an AV1 non-symmetric unsigned integer in `0...n` using equiprobable bits.
    def read_ns(n : Int32) : Int32
      return 0 if n <= 1
      w = n.bit_length
      m = (1 << w) - n
      v = read_literal(w - 1)
      return v if v < m
      (v << 1) - m + read_bool
    end

    # Decodes an AV1 unsigned Exp-Golomb value — AV1 Spec `decode_golomb()` (used for coeff > 14).
    def read_golomb : Int32
      length = 0
      while read_bool == 0
        length += 1
        raise Error.new("Invalid AV1 Golomb length") if length > 20
      end
      return 0 if length == 0
      x = read_literal(length)
      x + (1 << length) - 1
    end

    # Decodes an AV1 subexp value (used for loop restoration parameters).
    def read_subexp(ref : Int32, n : Int32, k : Int32) : Int32
      a = 0
      if read_bool != 0
        if read_bool != 0
          k += read_bool + 1
        end
        a = 1 << k
      end
      v = read_literal(k) + a
      if ref * 2 <= n
        inv_recenter(ref, v)
      else
        n - 1 - inv_recenter(n - 1 - ref, v)
      end
    end

    private def inv_recenter(r : Int32, v : Int32) : Int32
      if v > 2 * r
        v
      elsif (v & 1) != 0
        r - ((v + 1) >> 1)
      else
        r + (v >> 1)
      end
    end
  end
end
