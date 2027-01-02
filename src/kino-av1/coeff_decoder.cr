module Kino::AV1
  # AV1 Specification Section 5.11.39 & 8.3.2 Transform Block Coefficient Decoder.
  module CoeffDecoder
    include Constants

    TX_CLASS_2D = 0
    TX_CLASS_H  = 1
    TX_CLASS_V  = 2

    TX_TYPE_CLASS = StaticArray[
      TX_CLASS_2D, # DCT_DCT
      TX_CLASS_2D, # ADST_DCT
      TX_CLASS_2D, # DCT_ADST
      TX_CLASS_2D, # ADST_ADST
      TX_CLASS_2D, # FLIPADST_DCT
      TX_CLASS_2D, # DCT_FLIPADST
      TX_CLASS_2D, # FLIPADST_FLIPADST
      TX_CLASS_2D, # ADST_FLIPADST
      TX_CLASS_2D, # FLIPADST_ADST
      TX_CLASS_2D, # IDTX
      TX_CLASS_V,  # V_DCT
      TX_CLASS_H,  # H_DCT
      TX_CLASS_V,  # V_ADST
      TX_CLASS_H,  # H_ADST
      TX_CLASS_V,  # V_FLIPADST
      TX_CLASS_H,  # H_FLIPADST
    ]

    # Symbol -> TxType mappings matching CdfTables order
    TXTP_INTRA2 = StaticArray[IDTX, DCT_DCT, ADST_ADST, ADST_DCT, DCT_ADST]
    TXTP_INTRA1 = StaticArray[IDTX, DCT_DCT, V_DCT, H_DCT, ADST_ADST, ADST_DCT, DCT_ADST]
    TXTP_INTER2 = StaticArray[
      IDTX, V_DCT, H_DCT, DCT_DCT, ADST_DCT, DCT_ADST, FLIPADST_DCT,
      DCT_FLIPADST, ADST_ADST, FLIPADST_FLIPADST, ADST_FLIPADST, FLIPADST_ADST,
    ]
    TXTP_INTER1 = StaticArray[
      IDTX, V_DCT, H_DCT, V_ADST, H_ADST, V_FLIPADST, H_FLIPADST,
      DCT_DCT, ADST_DCT, DCT_ADST, FLIPADST_DCT, DCT_FLIPADST,
      ADST_ADST, FLIPADST_FLIPADST, ADST_FLIPADST, FLIPADST_ADST,
    ]
    TXTP_INTER3 = StaticArray[IDTX, DCT_DCT]

    # AV1 Spec Section 5.11.40: IntraMode_To_TxType for chroma (0..13)
    TXTP_FROM_UVMODE = StaticArray[
      DCT_DCT,   # DC_PRED
      ADST_DCT,  # V_PRED
      DCT_ADST,  # H_PRED
      DCT_DCT,   # D45_PRED
      ADST_ADST, # D135_PRED
      ADST_DCT,  # D113_PRED
      DCT_ADST,  # D157_PRED
      DCT_ADST,  # D203_PRED
      ADST_DCT,  # D67_PRED
      ADST_ADST, # SMOOTH_PRED
      ADST_DCT,  # SMOOTH_V_PRED
      DCT_ADST,  # SMOOTH_H_PRED
      ADST_ADST, # PAETH_PRED
      DCT_DCT,   # UV_CFL_PRED
    ]

    # 2D base token context offset tables for top-left 5x5 region (AV1 Spec Section 8.3.2)
    # Indexed by shape: 0 = (w == h), 1 = (w > h), 2 = (w < h)
    LO_CTX_OFFSETS = StaticArray[
      StaticArray[
        0, 1, 6, 6, 21,
        1, 6, 6, 21, 21,
        6, 6, 21, 21, 21,
        6, 21, 21, 21, 21,
        21, 21, 21, 21, 21,
      ],
      StaticArray[
        0, 16, 6, 6, 21,
        16, 16, 6, 21, 21,
        16, 16, 21, 21, 21,
        16, 16, 21, 21, 21,
        16, 16, 21, 21, 21,
      ],
      StaticArray[
        0, 11, 11, 11, 11,
        11, 11, 11, 11, 11,
        6, 6, 21, 21, 21,
        6, 21, 21, 21, 21,
        21, 21, 21, 21, 21,
      ],
    ]

    # Maps mag sum (0..15) to context offset (0..4) for 2D/1D base_tok
    BASE_CTX_FROM_MAG = StaticArray[0, 1, 1, 2, 2, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4, 4]

    # Maps mag sum (0..15) to context offset (0..6) for br_tok
    BR_CTX_FROM_MAG = StaticArray[0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 6, 6, 6]

    # TX size context (0..4) for each of the 19 TX sizes
    TXS_CTX = StaticArray[
      0, 1, 2, 3, 4,
      1, 1, 2, 2, 3, 3, 4, 4,
      1, 1, 2, 2, 3, 3,
    ]

    # Precomputed scan orders: SCAN_2D[tx_size][c] = y * sw + x (raster index)
    private def self.build_scan_2d(tx_size : Int32) : Array(UInt16)
      w = TX_WIDTH[tx_size]
      h = TX_HEIGHT[tx_size]
      sw = w < 32 ? w : 32
      sh = h < 32 ? h : 32
      scan = Array(UInt16).new(sw * sh)
      if sw == sh
        # Square alternating zig-zag
        (sw + sh - 1).times do |d|
          if (d & 1) == 1
            # col decreases, row increases: (1,0), (0,1)
            c_start = Math.min(d, sw - 1)
            c_end = Math.max(0, d - sh + 1)
            c_start.downto(c_end) do |c|
              r = d - c
              scan << (r * sw + c).to_u16
            end
          else
            # row decreases, col increases: (0,2), (1,1), (2,0)
            r_start = Math.min(d, sh - 1)
            r_end = Math.max(0, d - sw + 1)
            r_start.downto(r_end) do |r|
              c = d - r
              scan << (r * sw + c).to_u16
            end
          end
        end
      else
        # Rectangular non-alternating diagonal: col decreases, row increases
        (sw + sh - 1).times do |d|
          c_start = Math.min(d, sw - 1)
          c_end = Math.max(0, d - sh + 1)
          c_start.downto(c_end) do |c|
            r = d - c
            scan << (r * sw + c).to_u16
          end
        end
      end
      scan
    end

    # Column-major scan (used for TX_CLASS_H: horizontal 1D transform, energy along rows -> scan cols inner? Wait: col_scan = row varies first!)
    private def self.build_scan_col(tx_size : Int32) : Array(UInt16)
      w = TX_WIDTH[tx_size]
      h = TX_HEIGHT[tx_size]
      sw = w < 32 ? w : 32
      sh = h < 32 ? h : 32
      scan = Array(UInt16).new(sw * sh)
      sw.times do |c|
        sh.times do |r|
          scan << (r * sw + c).to_u16
        end
      end
      scan
    end

    # Row-major scan (used for TX_CLASS_V)
    private def self.build_scan_row(tx_size : Int32) : Array(UInt16)
      w = TX_WIDTH[tx_size]
      h = TX_HEIGHT[tx_size]
      sw = w < 32 ? w : 32
      sh = h < 32 ? h : 32
      scan = Array(UInt16).new(sw * sh)
      sh.times do |r|
        sw.times do |c|
          scan << (r * sw + c).to_u16
        end
      end
      scan
    end

    SCAN_2D  = Array(Array(UInt16)).new(TX_SIZES_ALL) { |i| build_scan_2d(i) }
    SCAN_COL = Array(Array(UInt16)).new(TX_SIZES_ALL) { |i| build_scan_col(i) }
    SCAN_ROW = Array(Array(UInt16)).new(TX_SIZES_ALL) { |i| build_scan_row(i) }

    # Returns the TX set for `(tx_size, is_inter, reduced_tx_set)` (AV1 Spec Section 5.11.49).
    def self.get_tx_set(tx_size : Int32, is_inter : Bool, reduced_tx_set : Bool) : Int32
      tx_sz_sqr = TX_SIZE_SQR[tx_size]
      tx_sz_sqr_up = TX_SIZE_SQR_UP[tx_size]
      return TX_SET_DCTONLY if tx_sz_sqr_up > TX_32X32
      if is_inter
        return TX_SET_INTER_3 if reduced_tx_set || tx_sz_sqr_up == TX_32X32
        return TX_SET_INTER_2 if tx_sz_sqr == TX_16X16
        return TX_SET_INTER_1
      else
        return TX_SET_DCTONLY if tx_sz_sqr_up == TX_32X32
        return TX_SET_INTRA_2 if reduced_tx_set || tx_sz_sqr == TX_16X16
        return TX_SET_INTRA_1
      end
    end

    # Decodes `tx_type` for a luma transform block (AV1 Spec Section 5.11.40).
    def self.read_tx_type(
      ec : SymbolDecoder,
      cdf : CdfContext,
      tx_size : Int32,
      is_inter : Bool,
      y_mode : Int32,
      reduced_tx_set : Bool,
      q_idx : Int32,
      lossless : Bool,
    ) : Int32
      return DCT_DCT if lossless || q_idx == 0
      tx_set = get_tx_set(tx_size, is_inter, reduced_tx_set)
      return DCT_DCT if tx_set == TX_SET_DCTONLY

      tx_sz_sqr = TX_SIZE_SQR[tx_size]
      case tx_set
      when TX_SET_INTRA_1
        sym = ec.read_symbol(cdf.txtp_intra1(tx_sz_sqr, y_mode), 6)
        TXTP_INTRA1[sym]
      when TX_SET_INTRA_2
        sym = ec.read_symbol(cdf.txtp_intra2(tx_sz_sqr, y_mode), 4)
        TXTP_INTRA2[sym]
      when TX_SET_INTER_1
        sym = ec.read_symbol(cdf.txtp_inter1(tx_sz_sqr), 15)
        TXTP_INTER1[sym]
      when TX_SET_INTER_2
        sym = ec.read_symbol(cdf.txtp_inter2, 11)
        TXTP_INTER2[sym]
      when TX_SET_INTER_3
        sym = ec.read_bool_adapt(cdf.txtp_inter3(tx_sz_sqr))
        TXTP_INTER3[sym]
      else
        DCT_DCT
      end
    end

    # AV1 Spec Section 5.11.40: Inter chroma tx_type derived from collocated luma tx_type
    def self.get_uv_inter_tx_type(uv_tx_size : Int32, luma_tx_type : Int32, reduced_tx_set : Bool) : Int32
      tx_set = get_tx_set(uv_tx_size, true, reduced_tx_set)
      case tx_set
      when TX_SET_DCTONLY
        DCT_DCT
      when TX_SET_INTER_3
        luma_tx_type == IDTX ? IDTX : DCT_DCT
      when TX_SET_INTER_2
        (luma_tx_type >= V_ADST && luma_tx_type <= H_FLIPADST) ? DCT_DCT : luma_tx_type
      else
        luma_tx_type
      end
    end

    # Decodes one transform block's coefficients into `coeffs` (raster `y * sw + x`,
    # already dequantized). Returns `{eob, tx_type, cul_level, dc_category}`.
    def self.decode_coeffs(
      ec : SymbolDecoder,
      cdf : CdfContext,
      plane : Int32,
      tx_size : Int32,
      bsize : Int32,
      is_inter : Bool,
      y_mode : Int32,
      reduced_tx_set : Bool,
      lossless : Bool,
      q_idx : Int32,
      dc_q : Int32,
      ac_q : Int32,
      above_ctx : Int32,
      left_ctx : Int32,
      above_dc_sign : Int32,
      left_dc_sign : Int32,
      coeffs : Pointer(Int32),
      levels : Pointer(UInt8),
      luma_tx_type : Int32 = DCT_DCT,
    ) : {Int32, Int32, Int32, Int32}
      ptype = plane > 0 ? 1 : 0
      w = TX_WIDTH[tx_size]
      h = TX_HEIGHT[tx_size]
      sw = w < 32 ? w : 32
      sh = h < 32 ? h : 32
      txs_ctx = TXS_CTX[tx_size]

      # 1. txb_skip (all_zero)
      skip_ctx = get_txb_skip_context(tx_size, bsize, plane, above_ctx, left_ctx)
      all_zero = ec.read_bool_adapt(cdf.coef_skip(txs_ctx, skip_ctx))
      if all_zero != 0
        return {0, DCT_DCT, 0, 0}
      end

      # 2. tx_type (luma: coded; chroma: derived from uv_mode for intra, or collocated luma tx_type for inter)
      tx_type = if plane == 0
                  read_tx_type(ec, cdf, tx_size, is_inter, y_mode, reduced_tx_set, q_idx, lossless)
                elsif lossless
                  DCT_DCT
                elsif !is_inter
                  TX_SIZE_SQR_UP[tx_size] <= TX_16X16 ? TXTP_FROM_UVMODE[y_mode] : DCT_DCT
                else
                  get_uv_inter_tx_type(tx_size, luma_tx_type, reduced_tx_set)
                end
      tx_class = TX_TYPE_CLASS[tx_type]

      # 3. EOB
      eob_ctx = tx_class == TX_CLASS_2D ? 0 : 1
      eob_pt = case sw * sh
               when  16 then ec.read_symbol(cdf.eob_bin_16(ptype, eob_ctx), 4)
               when  32 then ec.read_symbol(cdf.eob_bin_32(ptype, eob_ctx), 5)
               when  64 then ec.read_symbol(cdf.eob_bin_64(ptype, eob_ctx), 6)
               when 128 then ec.read_symbol(cdf.eob_bin_128(ptype, eob_ctx), 7)
               when 256 then ec.read_symbol(cdf.eob_bin_256(ptype, eob_ctx), 8)
               when 512 then ec.read_symbol(cdf.eob_bin_512(ptype), 9)
               else          ec.read_symbol(cdf.eob_bin_1024(ptype), 10)
               end + 1

      eob = if eob_pt < 2
              1
            else
              extra_bits = eob_pt - 2
              val = (1 << extra_bits) + 1
              if extra_bits > 0
                hi = ec.read_bool_adapt(cdf.eob_hi_bit(txs_ctx, ptype, eob_pt - 3))
                val += hi << (extra_bits - 1)
                (extra_bits - 2).downto(0) do |b|
                  val += ec.read_bool << b
                end
              end
              val
            end

      # 4. Scan order
      scan = case tx_class
             when TX_CLASS_H then SCAN_COL[tx_size]
             when TX_CLASS_V then SCAN_ROW[tx_size]
             else                 SCAN_2D[tx_size]
             end

      # Clear levels & coeffs for active sw x sh area
      # Levels buffer is padded with stride `sw + 4` and 4 extra rows at bottom for branchless neighbor reads!
      lstride = sw + 4
      ((sh + 4) * lstride).times { |i| levels[i] = 0_u8 }
      (sw * sh).times { |i| coeffs[i] = 0 }

      # 5. Reverse scan: decode coeff_base_eob, coeff_base, and coeff_br
      # First, c = eob - 1 (coeff_base_eob)
      c = eob - 1
      pos = scan[c].to_i32
      row = pos // sw
      col = pos % sw
      eob_base_ctx = get_eob_base_context(c, sw * sh)
      level = ec.read_symbol(cdf.eob_base_tok(txs_ctx, ptype, eob_base_ctx), 2) + 1
      if level > 2
        br_ctx = get_br_context(levels, lstride, row, col, tx_class)
        level += read_br(ec, cdf, txs_ctx, ptype, br_ctx)
      end
      levels[row * lstride + col] = (level > 255 ? 255 : level).to_u8
      coeffs[pos] = level

      shape = w == h ? 0 : (w > h ? 1 : 2)
      # Remaining c = eob - 2 down to 0
      c -= 1
      while c >= 0
        pos = scan[c].to_i32
        row = pos // sw
        col = pos % sw
        base_ctx = get_base_context(levels, lstride, row, col, tx_class, shape)
        level = if tx_class == TX_CLASS_2D
                  ec.read_symbol(cdf.base_tok_2d(txs_ctx, ptype, base_ctx), 3)
                else
                  ec.read_symbol(cdf.base_tok_1d(txs_ctx, ptype, base_ctx), 3)
                end
        if level > 2
          br_ctx = get_br_context(levels, lstride, row, col, tx_class)
          level += read_br(ec, cdf, txs_ctx, ptype, br_ctx)
        end
        levels[row * lstride + col] = (level > 255 ? 255 : level).to_u8
        coeffs[pos] = level
        c -= 1
      end

      # 6. Forward scan: signs + Golomb + dequantization
      dq_shift = txs_ctx >= 3 ? (txs_ctx - 2) : 0
      cul_level = 0
      dc_category = 0

      eob.times do |idx|
        pos = scan[idx].to_i32
        lv = coeffs[pos]
        next if lv == 0

        sign = if pos == 0
                 dc_ctx = get_dc_sign_context(above_dc_sign, left_dc_sign)
                 ec.read_bool_adapt(cdf.dc_sign(ptype, dc_ctx))
               else
                 ec.read_bool
               end

        if lv > 14
          lv += ec.read_golomb
        end

        cul_level += lv
        if pos == 0
          dc_category = sign != 0 ? 1 : 2
        end

        q = pos == 0 ? dc_q : ac_q
        dq = (lv.to_i64 * q.to_i64) >> dq_shift
        coeffs[pos] = (sign != 0 ? -dq : dq).to_i32
      end

      cul_level = 63 if cul_level > 63
      {eob, tx_type, cul_level, dc_category}
    end

    @[AlwaysInline]
    private def self.read_br(ec : SymbolDecoder, cdf : CdfContext, txs_ctx : Int32, ptype : Int32, br_ctx : Int32) : Int32
      br_cdf = cdf.br_tok(txs_ctx, ptype, br_ctx)
      extra = 0
      4.times do
        k = ec.read_symbol(br_cdf, 3)
        extra += k
        break if k < 3
      end
      extra
    end

    SKIP_CTX_5X5 = StaticArray[
      1, 2, 2, 2, 3,
      2, 4, 4, 4, 5,
      2, 4, 4, 4, 5,
      2, 4, 4, 4, 5,
      3, 5, 5, 5, 6,
    ]

    # AV1 Spec Section 8.3.2: get_txb_skip_context (0..12)
    private def self.get_txb_skip_context(tx_size : Int32, bsize : Int32, plane : Int32, above_ctx : Int32, left_ctx : Int32) : Int32
      if plane == 0
        bw = BLOCK_WIDTH[bsize]
        bh = BLOCK_HEIGHT[bsize]
        tw = TX_WIDTH[tx_size]
        th = TX_HEIGHT[tx_size]
        if bw == tw && bh == th
          return 0
        end
        top = above_ctx < 4 ? above_ctx : 4
        left = left_ctx < 4 ? left_ctx : 4
        SKIP_CTX_5X5[top * 5 + left]
      else
        ctx = (above_ctx > 0 ? 1 : 0) + (left_ctx > 0 ? 1 : 0)
        bw = BLOCK_WIDTH[bsize]
        bh = BLOCK_HEIGHT[bsize]
        tw = TX_WIDTH[tx_size]
        th = TX_HEIGHT[tx_size]
        offset = (bw == tw && bh == th) ? 7 : 10
        offset + ctx
      end
    end

    # AV1 Spec Section 8.3.2: coeff_base_eob context (0..3)
    @[AlwaysInline]
    private def self.get_eob_base_context(c : Int32, area : Int32) : Int32
      return 0 if c == 0
      return 1 if c <= (area >> 3)
      return 2 if c <= (area >> 2)
      3
    end

    # AV1 Spec Section 8.3.2: coeff_base context (2D: 0..25, 1D: 0..14)
    @[AlwaysInline]
    private def self.get_base_context(levels : Pointer(UInt8), stride : Int32, row : Int32, col : Int32, tx_class : Int32, shape : Int32) : Int32
      return 0 if row == 0 && col == 0 && tx_class == TX_CLASS_2D

      base = row * stride + col
      if tx_class == TX_CLASS_2D
        mag = Math.min(levels[base + 1].to_i32, 3) +
              Math.min(levels[base + stride].to_i32, 3) +
              Math.min(levels[base + stride + 1].to_i32, 3) +
              Math.min(levels[base + 2].to_i32, 3) +
              Math.min(levels[base + 2 * stride].to_i32, 3)
        ctx = (mag + 1) >> 1
        ctx = 4 if ctx > 4
        rr = row < 4 ? row : 4
        cc = col < 4 ? col : 4
        ctx + LO_CTX_OFFSETS[shape][rr * 5 + cc]
      elsif tx_class == TX_CLASS_H
        mag = Math.min(levels[base + 1].to_i32, 3) +
              Math.min(levels[base + stride].to_i32, 3) +
              Math.min(levels[base + 2].to_i32, 3) +
              Math.min(levels[base + 3].to_i32, 3) +
              Math.min(levels[base + 4].to_i32, 3)
        ctx = (mag + 1) >> 1
        ctx = 4 if ctx > 4
        col == 0 ? ctx : (col == 1 ? ctx + 5 : ctx + 10)
      else # TX_CLASS_V
        mag = Math.min(levels[base + 1].to_i32, 3) +
              Math.min(levels[base + stride].to_i32, 3) +
              Math.min(levels[base + 2 * stride].to_i32, 3) +
              Math.min(levels[base + 3 * stride].to_i32, 3) +
              Math.min(levels[base + 4 * stride].to_i32, 3)
        ctx = (mag + 1) >> 1
        ctx = 4 if ctx > 4
        row == 0 ? ctx : (row == 1 ? ctx + 5 : ctx + 10)
      end
    end

    # AV1 Spec Section 8.3.2: coeff_br context (0..20)
    @[AlwaysInline]
    private def self.get_br_context(levels : Pointer(UInt8), stride : Int32, row : Int32, col : Int32, tx_class : Int32) : Int32
      base = row * stride + col
      mag = if tx_class == TX_CLASS_2D
              levels[base + 1].to_i32 +
                levels[base + stride].to_i32 +
                levels[base + stride + 1].to_i32
            elsif tx_class == TX_CLASS_H
              levels[base + 1].to_i32 +
                levels[base + stride].to_i32 +
                levels[base + 2].to_i32
            else # TX_CLASS_V
              levels[base + 1].to_i32 +
                levels[base + stride].to_i32 +
                levels[base + 2 * stride].to_i32
            end
      # Wait: AV1 Spec clamps each neighbor or clamps mag = min((mag + 1) >> 1, 6)!
      # Wait: Spec Section 8.3.2: each neighbor level is already stored as full level (capped at 255),
      # actually Spec uses `Quant[pos]` capped at `BR_CDF_SIZE + 1`? No! Spec says:
      # `mag = min(levels[...], 3)`? NO! Spec says `levels[...]` WITHOUT min(..., 3), then `mag = min((mag + 1) >> 1, 6)`!
      # Wait: let's double check! For coeff_br, `levels` stores `base + br` (so up to 15), and `mag = min((mag + 1) >> 1, 6)`!
      ctx = (mag + 1) >> 1
      ctx = 6 if ctx > 6
      return ctx if row == 0 && col == 0
      if tx_class == TX_CLASS_2D
        (row < 2 && col < 2) ? (ctx + 7) : (ctx + 14)
      elsif tx_class == TX_CLASS_H
        col == 0 ? (ctx + 7) : (ctx + 14)
      else # TX_CLASS_V
        row == 0 ? (ctx + 7) : (ctx + 14)
      end
    end

    # AV1 Spec Section 8.3.2: dc_sign context (0..2)
    @[AlwaysInline]
    private def self.get_dc_sign_context(above_dc_sign : Int32, left_dc_sign : Int32) : Int32
      dc_sign = above_dc_sign + left_dc_sign
      dc_sign < 0 ? 1 : (dc_sign > 0 ? 2 : 0)
    end
  end
end
