module Kino::AV1
  # Exact AV1 Specification Section 7.13 Inverse 1D & 2D Transforms (8-bit).
  module Transforms
    include Constants

    # 1D transform kinds
    TX1D_DCT      = 0
    TX1D_ADST     = 1
    TX1D_FLIPADST = 2
    TX1D_IDTX     = 3

    # Maps TxType (0..15) -> {row_1d_type, col_1d_type}
    # Note: In AV1 spec, DCT_ADST means vertical=DCT, horizontal=ADST;
    # ADST_DCT means vertical=ADST, horizontal=DCT.
    TX_TYPE_TO_1D = StaticArray[
      {TX1D_DCT, TX1D_DCT},           # DCT_DCT
      {TX1D_DCT, TX1D_ADST},          # ADST_DCT (v=ADST, h=DCT)
      {TX1D_ADST, TX1D_DCT},          # DCT_ADST (v=DCT, h=ADST)
      {TX1D_ADST, TX1D_ADST},         # ADST_ADST
      {TX1D_DCT, TX1D_FLIPADST},      # FLIPADST_DCT
      {TX1D_FLIPADST, TX1D_DCT},      # DCT_FLIPADST
      {TX1D_FLIPADST, TX1D_FLIPADST}, # FLIPADST_FLIPADST
      {TX1D_FLIPADST, TX1D_ADST},     # ADST_FLIPADST
      {TX1D_ADST, TX1D_FLIPADST},     # FLIPADST_ADST
      {TX1D_IDTX, TX1D_IDTX},         # IDTX
      {TX1D_IDTX, TX1D_DCT},          # V_DCT (v=DCT, h=IDTX)
      {TX1D_DCT, TX1D_IDTX},          # H_DCT (v=IDTX, h=DCT)
      {TX1D_IDTX, TX1D_ADST},         # V_ADST
      {TX1D_ADST, TX1D_IDTX},         # H_ADST
      {TX1D_IDTX, TX1D_FLIPADST},     # V_FLIPADST
      {TX1D_FLIPADST, TX1D_IDTX},     # H_FLIPADST
    ]

    # Row shift per TX size (0..18) for 8-bit (AV1 Spec Section 7.13.3)
    ROW_SHIFT = StaticArray[
      0, # TX_4X4
      1, # TX_8X8
      2, # TX_16X16
      2, # TX_32X32
      2, # TX_64X64
      0, # TX_4X8
      0, # TX_8X4
      1, # TX_8X16
      1, # TX_16X8
      1, # TX_16X32
      1, # TX_32X16
      1, # TX_32X64
      1, # TX_64X32
      1, # TX_4X16
      1, # TX_16X4
      2, # TX_8X32
      2, # TX_32X8
      2, # TX_16X64
      2, # TX_64X16
    ]

    # AV1 Spec 12-bit cosine table: cos_bit = 12 -> round(4096 * cos(pi * k / 128))
    # cos(pi * k / 128) for k = 0..64
    COS128 = StaticArray[
      4096, 4095, 4091, 4085, 4076, 4065, 4052, 4036,
      4017, 3996, 3973, 3948, 3920, 3889, 3857, 3822,
      3784, 3745, 3703, 3659, 3612, 3564, 3513, 3461,
      3406, 3349, 3290, 3229, 3166, 3102, 3035, 2967,
      2896, 2824, 2751, 2675, 2598, 2520, 2440, 2359,
      2276, 2191, 2106, 2019, 1931, 1842, 1751, 1660,
      1567, 1474, 1380, 1285, 1189, 1092, 995, 897,
      799, 700, 601, 501, 401, 301, 201, 101,
      0,
    ]

    @[AlwaysInline]
    private def self.cos128(angle : Int32) : Int32
      a = angle & 255
      if a <= 64
        COS128[a]
      elsif a <= 128
        -COS128[128 - a]
      elsif a <= 192
        -COS128[a - 128]
      else
        COS128[256 - a]
      end
    end

    @[AlwaysInline]
    private def self.sin128(angle : Int32) : Int32
      cos128(angle - 64)
    end

    @[AlwaysInline]
    private def self.clip16(v : Int32) : Int32
      v < -32768 ? -32768 : (v > 32767 ? 32767 : v)
    end

    @[AlwaysInline]
    private def self.clip_u8(v : Int32) : UInt8
      v < 0 ? 0_u8 : (v > 255 ? 255_u8 : v.to_u8)
    end

    # Exact AV1 Spec butterfly B(a, b, angle):
    # For angle < 64: x = a*cos - b*sin, y = a*sin + b*cos
    # For angle > 64 (spec reflected butterfly): x = a*cos + b*sin, y = a*sin - b*cos
    @[AlwaysInline]
    private def self.rot(a : Int32, b : Int32, angle : Int32) : {Int32, Int32}
      c = cos128(angle)
      s = sin128(angle)
      if angle > 64
        x = ((a.to_i64 * c + b.to_i64 * s + 2048_i64) >> 12).to_i32
        y = ((a.to_i64 * s - b.to_i64 * c + 2048_i64) >> 12).to_i32
      else
        x = ((a.to_i64 * c - b.to_i64 * s + 2048_i64) >> 12).to_i32
        y = ((a.to_i64 * s + b.to_i64 * c + 2048_i64) >> 12).to_i32
      end
      {clip16(x), clip16(y)}
    end

    # Exact AV1 Spec half-butterfly H(a, b, sign):
    #   (a + b, a - b)
    @[AlwaysInline]
    private def self.bfly(a : Int32, b : Int32) : {Int32, Int32}
      {clip16(a + b), clip16(a - b)}
    end

    # --- 1D IDCT (4, 8, 16, 32, 64) per AV1 Spec Section 7.13.2.1 ---
    def self.idct4(t : Pointer(Int32), stride : Int32) : Nil
      t0 = t[0 * stride]
      t1 = t[1 * stride]
      t2 = t[2 * stride]
      t3 = t[3 * stride]

      u0, u1 = rot(t0, t2, 32) # Wait: spec IDCT4:
      # Spec 7.13.2.1:
      # bit-reversed: a0=t0, a1=t2, a2=t1, a3=t3
      # b0, b1: (a0 + a1) * cos(32), (a0 - a1) * cos(32)  [note: cos(32)=2896, sin(32)=2896]
      # b2, b3: rot(a2, a3, 48): x = a2*cos(48)-a3*sin(48), y = a2*sin(48)+a3*cos(48)
      # Wait: cos(48)=1567, sin(48)=3784!
      # Let's use exact spec formulas!
      s0 = clip16(((t0.to_i64 + t2.to_i64) * 2896_i64 + 2048_i64 >> 12).to_i32)
      s1 = clip16(((t0.to_i64 - t2.to_i64) * 2896_i64 + 2048_i64 >> 12).to_i32)
      s2 = clip16(((t1.to_i64 * 1567_i64 - t3.to_i64 * 3784_i64 + 2048_i64) >> 12).to_i32)
      s3 = clip16(((t1.to_i64 * 3784_i64 + t3.to_i64 * 1567_i64 + 2048_i64) >> 12).to_i32)

      t[0 * stride] = clip16(s0 + s3)
      t[1 * stride] = clip16(s1 + s2)
      t[2 * stride] = clip16(s1 - s2)
      t[3 * stride] = clip16(s0 - s3)
    end

    def self.idct8(t : Pointer(Int32), stride : Int32) : Nil
      # Bit-reverse 8: [0, 4, 2, 6, 1, 5, 3, 7]
      a0 = t[0 * stride]
      a1 = t[4 * stride]
      a2 = t[2 * stride]
      a3 = t[6 * stride]
      a4 = t[1 * stride]
      a5 = t[5 * stride]
      a6 = t[3 * stride]
      a7 = t[7 * stride]

      # Stage 1 (even = idct4 on a0,a2,a1,a3; odd = rotations on a4..a7)
      b0 = clip16((((a0.to_i64 + a1.to_i64) * 2896_i64 + 2048_i64) >> 12).to_i32)
      b1 = clip16((((a0.to_i64 - a1.to_i64) * 2896_i64 + 2048_i64) >> 12).to_i32)
      b2 = clip16(((a2.to_i64 * 1567_i64 - a3.to_i64 * 3784_i64 + 2048_i64) >> 12).to_i32)
      b3 = clip16(((a2.to_i64 * 3784_i64 + a3.to_i64 * 1567_i64 + 2048_i64) >> 12).to_i32)

      b4, b7 = rot(a4, a7, 56) # cos(56)=799, sin(56)=4017
      b5, b6 = rot(a5, a6, 24) # cos(24)=3406, sin(24)=2276

      # Stage 2
      c0, c3 = bfly(b0, b3)
      c1, c2 = bfly(b1, b2)
      c4, c5 = bfly(b4, b5)
      c7, c6 = bfly(b7, b6)

      # Stage 3
      d5 = clip16((((c6.to_i64 - c5.to_i64) * 2896_i64 + 2048_i64) >> 12).to_i32)
      d6 = clip16((((c6.to_i64 + c5.to_i64) * 2896_i64 + 2048_i64) >> 12).to_i32)

      # Stage 4
      t[0 * stride] = clip16(c0 + c7)
      t[1 * stride] = clip16(c1 + d6)
      t[2 * stride] = clip16(c2 + d5)
      t[3 * stride] = clip16(c3 + c4)
      t[4 * stride] = clip16(c3 - c4)
      t[5 * stride] = clip16(c2 - d5)
      t[6 * stride] = clip16(c1 - d6)
      t[7 * stride] = clip16(c0 - c7)
    end

    def self.idct16(t : Pointer(Int32), stride : Int32) : Nil
      idct16_spec(t, stride)
    end

    # Exact AV1 Spec 1D IDCT16 (calls idct8 on even indices)
    private def self.idct16_spec(t : Pointer(Int32), stride : Int32) : Nil
      idct8(t, stride << 1)

      in1 = t[1 * stride].to_i64; in3 = t[3 * stride].to_i64
      in5 = t[5 * stride].to_i64; in7 = t[7 * stride].to_i64
      in9 = t[9 * stride].to_i64; in11 = t[11 * stride].to_i64
      in13 = t[13 * stride].to_i64; in15 = t[15 * stride].to_i64

      t8a = ((in1 * 401 - in15 * 4076 + 2048) >> 12).to_i32
      t9a = ((in9 * 3166 - in7 * 2598 + 2048) >> 12).to_i32
      t10a = ((in5 * 1931 - in11 * 3612 + 2048) >> 12).to_i32
      t11a = ((in13 * 3920 - in3 * 1189 + 2048) >> 12).to_i32
      t12a = ((in13 * 1189 + in3 * 3920 + 2048) >> 12).to_i32
      t13a = ((in5 * 3612 + in11 * 1931 + 2048) >> 12).to_i32
      t14a = ((in9 * 2598 + in7 * 3166 + 2048) >> 12).to_i32
      t15a = ((in1 * 4076 + in15 * 401 + 2048) >> 12).to_i32

      t8 = clip16(t8a + t9a); t9 = clip16(t8a - t9a)
      t10 = clip16(t11a - t10a); t11 = clip16(t11a + t10a)
      t12 = clip16(t12a + t13a); t13 = clip16(t12a - t13a)
      t14 = clip16(t15a - t14a); t15 = clip16(t15a + t14a)

      t9a = ((t14.to_i64 * 1567 - t9.to_i64 * 3784 + 2048) >> 12).to_i32
      t14a = ((t14.to_i64 * 3784 + t9.to_i64 * 1567 + 2048) >> 12).to_i32
      t10a = ((-(t13.to_i64 * 3784 + t10.to_i64 * 1567) + 2048) >> 12).to_i32
      t13a = ((t13.to_i64 * 1567 - t10.to_i64 * 3784 + 2048) >> 12).to_i32

      t8a = clip16(t8 + t11); t9 = clip16(t9a + t10a)
      t10 = clip16(t9a - t10a); t11a = clip16(t8 - t11)
      t12a = clip16(t15 - t12); t13 = clip16(t14a - t13a)
      t14 = clip16(t14a + t13a); t15a = clip16(t15 + t12)

      t10a = (((t13.to_i64 - t10.to_i64) * 2896 + 2048) >> 12).to_i32
      t13a = (((t13.to_i64 + t10.to_i64) * 2896 + 2048) >> 12).to_i32
      t11 = (((t12a.to_i64 - t11a.to_i64) * 2896 + 2048) >> 12).to_i32
      t12 = (((t12a.to_i64 + t11a.to_i64) * 2896 + 2048) >> 12).to_i32

      t0 = t[0 * stride]; t1 = t[2 * stride]; t2 = t[4 * stride]; t3 = t[6 * stride]
      t4 = t[8 * stride]; t5 = t[10 * stride]; t6 = t[12 * stride]; t7 = t[14 * stride]

      t[0 * stride] = clip16(t0 + t15a); t[15 * stride] = clip16(t0 - t15a)
      t[1 * stride] = clip16(t1 + t14); t[14 * stride] = clip16(t1 - t14)
      t[2 * stride] = clip16(t2 + t13a); t[13 * stride] = clip16(t2 - t13a)
      t[3 * stride] = clip16(t3 + t12); t[12 * stride] = clip16(t3 - t12)
      t[4 * stride] = clip16(t4 + t11); t[11 * stride] = clip16(t4 - t11)
      t[5 * stride] = clip16(t5 + t10a); t[10 * stride] = clip16(t5 - t10a)
      t[6 * stride] = clip16(t6 + t9); t[9 * stride] = clip16(t6 - t9)
      t[7 * stride] = clip16(t7 + t8a); t[8 * stride] = clip16(t7 - t8a)
    end

    # Exact AV1 Spec 1D IDCT32 (calls idct16 on even indices)
    def self.idct32(t : Pointer(Int32), stride : Int32) : Nil
      idct16_spec(t, stride << 1)

      in1 = t[1 * stride].to_i64; in3 = t[3 * stride].to_i64
      in5 = t[5 * stride].to_i64; in7 = t[7 * stride].to_i64
      in9 = t[9 * stride].to_i64; in11 = t[11 * stride].to_i64
      in13 = t[13 * stride].to_i64; in15 = t[15 * stride].to_i64
      in17 = t[17 * stride].to_i64; in19 = t[19 * stride].to_i64
      in21 = t[21 * stride].to_i64; in23 = t[23 * stride].to_i64
      in25 = t[25 * stride].to_i64; in27 = t[27 * stride].to_i64
      in29 = t[29 * stride].to_i64; in31 = t[31 * stride].to_i64

      t16a = ((in1 * 201 - in31 * 4091 + 2048) >> 12).to_i32
      t17a = ((in17 * 3035 - in15 * 2751 + 2048) >> 12).to_i32
      t18a = ((in9 * 1751 - in23 * 3703 + 2048) >> 12).to_i32
      t19a = ((in25 * 3857 - in7 * 1380 + 2048) >> 12).to_i32
      t20a = ((in5 * 995 - in27 * 3973 + 2048) >> 12).to_i32
      t21a = ((in21 * 3513 - in11 * 2106 + 2048) >> 12).to_i32
      t22a = ((in13 * 2440 - in19 * 3290 + 2048) >> 12).to_i32
      t23a = ((in29 * 4052 - in3 * 601 + 2048) >> 12).to_i32
      t24a = ((in29 * 601 + in3 * 4052 + 2048) >> 12).to_i32
      t25a = ((in13 * 3290 + in19 * 2440 + 2048) >> 12).to_i32
      t26a = ((in21 * 2106 + in11 * 3513 + 2048) >> 12).to_i32
      t27a = ((in5 * 3973 + in27 * 995 + 2048) >> 12).to_i32
      t28a = ((in25 * 1380 + in7 * 3857 + 2048) >> 12).to_i32
      t29a = ((in9 * 3703 + in23 * 1751 + 2048) >> 12).to_i32
      t30a = ((in17 * 2751 + in15 * 3035 + 2048) >> 12).to_i32
      t31a = ((in1 * 4091 + in31 * 201 + 2048) >> 12).to_i32

      t16 = clip16(t16a + t17a); t17 = clip16(t16a - t17a)
      t18 = clip16(t19a - t18a); t19 = clip16(t19a + t18a)
      t20 = clip16(t20a + t21a); t21 = clip16(t20a - t21a)
      t22 = clip16(t23a - t22a); t23 = clip16(t23a + t22a)
      t24 = clip16(t24a + t25a); t25 = clip16(t24a - t25a)
      t26 = clip16(t27a - t26a); t27 = clip16(t27a + t26a)
      t28 = clip16(t28a + t29a); t29 = clip16(t28a - t29a)
      t30 = clip16(t31a - t30a); t31 = clip16(t31a + t30a)

      t17a = ((t30.to_i64 * 799 - t17.to_i64 * 4017 + 2048) >> 12).to_i32
      t30a = ((t30.to_i64 * 4017 + t17.to_i64 * 799 + 2048) >> 12).to_i32
      t18a = ((-(t29.to_i64 * 4017 + t18.to_i64 * 799) + 2048) >> 12).to_i32
      t29a = ((t29.to_i64 * 799 - t18.to_i64 * 4017 + 2048) >> 12).to_i32
      t21a = ((t26.to_i64 * 3406 - t21.to_i64 * 2276 + 2048) >> 12).to_i32
      t26a = ((t26.to_i64 * 2276 + t21.to_i64 * 3406 + 2048) >> 12).to_i32
      t22a = ((-(t25.to_i64 * 2276 + t22.to_i64 * 3406) + 2048) >> 12).to_i32
      t25a = ((t25.to_i64 * 3406 - t22.to_i64 * 2276 + 2048) >> 12).to_i32

      t16a = clip16(t16 + t19); t17 = clip16(t17a + t18a)
      t18 = clip16(t17a - t18a); t19a = clip16(t16 - t19)
      t20a = clip16(t23 - t20); t21 = clip16(t22a - t21a)
      t22 = clip16(t22a + t21a); t23a = clip16(t23 + t20)
      t24a = clip16(t24 + t27); t25 = clip16(t25a + t26a)
      t26 = clip16(t25a - t26a); t27a = clip16(t24 - t27)
      t28a = clip16(t31 - t28); t29 = clip16(t30a - t29a)
      t30 = clip16(t30a + t29a); t31a = clip16(t31 + t28)

      t18a = ((t29.to_i64 * 1567 - t18.to_i64 * 3784 + 2048) >> 12).to_i32
      t29a = ((t29.to_i64 * 3784 + t18.to_i64 * 1567 + 2048) >> 12).to_i32
      t19 = ((t28a.to_i64 * 1567 - t19a.to_i64 * 3784 + 2048) >> 12).to_i32
      t28 = ((t28a.to_i64 * 3784 + t19a.to_i64 * 1567 + 2048) >> 12).to_i32
      t20 = ((-(t27a.to_i64 * 3784 + t20a.to_i64 * 1567) + 2048) >> 12).to_i32
      t27 = ((t27a.to_i64 * 1567 - t20a.to_i64 * 3784 + 2048) >> 12).to_i32
      t21a = ((-(t26.to_i64 * 3784 + t21.to_i64 * 1567) + 2048) >> 12).to_i32
      t26a = ((t26.to_i64 * 1567 - t21.to_i64 * 3784 + 2048) >> 12).to_i32

      t16 = clip16(t16a + t23a); t17a = clip16(t17 + t22)
      t18 = clip16(t18a + t21a); t19a = clip16(t19 + t20)
      t20a = clip16(t19 - t20); t21 = clip16(t18a - t21a)
      t22a = clip16(t17 - t22); t23 = clip16(t16a - t23a)
      t24 = clip16(t31a - t24a); t25a = clip16(t30 - t25)
      t26 = clip16(t29a - t26a); t27a = clip16(t28 - t27)
      t28a = clip16(t28 + t27); t29 = clip16(t29a + t26a)
      t30a = clip16(t30 + t25); t31 = clip16(t31a + t24a)

      t20 = (((t27a.to_i64 - t20a.to_i64) * 2896 + 2048) >> 12).to_i32
      t27 = (((t27a.to_i64 + t20a.to_i64) * 2896 + 2048) >> 12).to_i32
      t21a = (((t26.to_i64 - t21.to_i64) * 2896 + 2048) >> 12).to_i32
      t26a = (((t26.to_i64 + t21.to_i64) * 2896 + 2048) >> 12).to_i32
      t22 = (((t25a.to_i64 - t22a.to_i64) * 2896 + 2048) >> 12).to_i32
      t25 = (((t25a.to_i64 + t22a.to_i64) * 2896 + 2048) >> 12).to_i32
      t23a = (((t24.to_i64 - t23.to_i64) * 2896 + 2048) >> 12).to_i32
      t24a = (((t24.to_i64 + t23.to_i64) * 2896 + 2048) >> 12).to_i32

      ev = StaticArray(Int32, 16).new { |i| t[(i * 2) * stride] }
      od = StaticArray[t16, t17a, t18, t19a, t20, t21a, t22, t23a, t24a, t25, t26a, t27, t28a, t29, t30a, t31]
      16.times do |i|
        t[i * stride] = clip16(ev[i] + od[15 - i])
        t[(31 - i) * stride] = clip16(ev[i] - od[15 - i])
      end
    end

    # Clean spec-exact IDCT64 (AV1 Spec Section 7.13.2.5)
    # Note: In AV1, only the first 32 coefficients are non-zero for 64-pt DCT!
    def self.idct64(t : Pointer(Int32), stride : Int32) : Nil
      a = StaticArray(Int32, 64).new(0)
      # Bit-reverse 64 (only inputs 0..31 can be non-zero; 32..63 are 0)
      32.times do |i|
        rev = ((i & 1) << 5) | ((i & 2) << 3) | ((i & 4) << 1) | ((i & 8) >> 1) | ((i & 16) >> 3) | ((i & 32) >> 5)
        a[rev] = t[i * stride]
      end

      # Stage 1 (odd 32..63, note a[32..63] has every other element from 1,3,5..31)
      b = a
      b[32], b[63] = rot(a[32], a[63], 63)
      b[33], b[62] = rot(a[33], a[62], 31)
      b[34], b[61] = rot(a[34], a[61], 47)
      b[35], b[60] = rot(a[35], a[60], 15)
      b[36], b[59] = rot(a[36], a[59], 55)
      b[37], b[58] = rot(a[37], a[58], 23)
      b[38], b[57] = rot(a[38], a[57], 39)
      b[39], b[56] = rot(a[39], a[56], 7)
      b[40], b[55] = rot(a[40], a[55], 59)
      b[41], b[54] = rot(a[41], a[54], 27)
      b[42], b[53] = rot(a[42], a[53], 43)
      b[43], b[52] = rot(a[43], a[52], 11)
      b[44], b[51] = rot(a[44], a[51], 51)
      b[45], b[50] = rot(a[45], a[50], 19)
      b[46], b[49] = rot(a[46], a[49], 35)
      b[47], b[48] = rot(a[47], a[48], 3)

      # Stage 2
      c = b
      c[16], c[31] = rot(b[16], b[31], 62)
      c[17], c[30] = rot(b[17], b[30], 30)
      c[18], c[29] = rot(b[18], b[29], 46)
      c[19], c[28] = rot(b[19], b[28], 14)
      c[20], c[27] = rot(b[20], b[27], 54)
      c[21], c[26] = rot(b[21], b[26], 22)
      c[22], c[25] = rot(b[22], b[25], 38)
      c[23], c[24] = rot(b[23], b[24], 6)
      i = 32
      while i < 64
        c[i], c[i + 1] = bfly(b[i], b[i + 1])
        c[i + 3], c[i + 2] = bfly(b[i + 3], b[i + 2])
        i += 4
      end

      # Stage 3
      d = c
      d[8], d[15] = rot(c[8], c[15], 60)
      d[9], d[14] = rot(c[9], c[14], 28)
      d[10], d[13] = rot(c[10], c[13], 44)
      d[11], d[12] = rot(c[11], c[12], 12)
      i = 16
      while i < 32
        d[i], d[i + 1] = bfly(c[i], c[i + 1])
        d[i + 3], d[i + 2] = bfly(c[i + 3], c[i + 2])
        i += 4
      end
      d[33], d[62] = rot(c[33], c[62], 124)
      d[34], d[61] = rot(c[34], c[61], 92)
      d[37], d[58] = rot(c[37], c[58], 108)
      d[38], d[57] = rot(c[38], c[57], 76)
      d[41], d[54] = rot(c[41], c[54], 116)
      d[42], d[53] = rot(c[42], c[53], 84)
      d[45], d[50] = rot(c[45], c[50], 100)
      d[46], d[49] = rot(c[46], c[49], 68)

      # Stage 4
      e = d
      e[4], e[7] = rot(d[4], d[7], 56)
      e[5], e[6] = rot(d[5], d[6], 24)
      e[8], e[9] = bfly(d[8], d[9])
      e[11], e[10] = bfly(d[11], d[10])
      e[12], e[13] = bfly(d[12], d[13])
      e[15], e[14] = bfly(d[15], d[14])
      e[17], e[30] = rot(d[17], d[30], 120)
      e[18], e[29] = rot(d[18], d[29], 88)
      e[21], e[26] = rot(d[21], d[26], 104)
      e[22], e[25] = rot(d[22], d[25], 72)
      i = 32
      while i < 64
        e[i], e[i + 3] = bfly(d[i], d[i + 3])
        e[i + 1], e[i + 2] = bfly(d[i + 1], d[i + 2])
        e[i + 7], e[i + 4] = bfly(d[i + 7], d[i + 4])
        e[i + 6], e[i + 5] = bfly(d[i + 6], d[i + 5])
        i += 8
      end

      # Stage 5
      f = e
      f[0] = clip16((((e[0].to_i64 + e[1].to_i64) * 2896_i64 + 2048_i64) >> 12).to_i32)
      f[1] = clip16((((e[0].to_i64 - e[1].to_i64) * 2896_i64 + 2048_i64) >> 12).to_i32)
      f[2], f[3] = rot(e[2], e[3], 48)
      f[4], f[5] = bfly(e[4], e[5])
      f[7], f[6] = bfly(e[7], e[6])
      f[9], f[14] = rot(e[9], e[14], 112)
      f[10], f[13] = rot(e[10], e[13], 80)
      i = 16
      while i < 32
        f[i], f[i + 3] = bfly(e[i], e[i + 3])
        f[i + 1], f[i + 2] = bfly(e[i + 1], e[i + 2])
        f[i + 7], f[i + 4] = bfly(e[i + 7], e[i + 4])
        f[i + 6], f[i + 5] = bfly(e[i + 6], e[i + 5])
        i += 8
      end
      f[34], f[61] = rot(e[34], e[61], 120)
      f[35], f[60] = rot(e[35], e[60], 120)
      f[36], f[59] = rot(e[36], e[59], 88)
      f[37], f[58] = rot(e[37], e[58], 88)
      f[42], f[53] = rot(e[42], e[53], 104)
      f[43], f[52] = rot(e[43], e[52], 104)
      f[44], f[51] = rot(e[44], e[51], 72)
      f[45], f[50] = rot(e[45], e[50], 72)

      # Stage 6
      g = f
      g[0], g[3] = bfly(f[0], f[3])
      g[1], g[2] = bfly(f[1], f[2])
      g[5], g[6] = rot(f[5], f[6], 96)
      g[8], g[11] = bfly(f[8], f[11])
      g[9], g[10] = bfly(f[9], f[10])
      g[15], g[12] = bfly(f[15], f[12])
      g[14], g[13] = bfly(f[14], f[13])
      g[18], g[29] = rot(f[18], f[29], 112)
      g[19], g[28] = rot(f[19], f[28], 112)
      g[20], g[27] = rot(f[20], f[27], 80)
      g[21], g[26] = rot(f[21], f[26], 80)
      i = 32
      while i < 64
        4.times do |j|
          g[i + j], g[i + 7 - j] = bfly(f[i + j], f[i + 7 - j])
          g[i + 15 - j], g[i + 8 + j] = bfly(f[i + 15 - j], f[i + 8 + j])
        end
        i += 16
      end

      # Stage 7
      h = g
      4.times { |j| h[j], h[7 - j] = bfly(g[j], g[7 - j]) }
      h[10], h[13] = rot(g[10], g[13], 96)
      h[11], h[12] = rot(g[11], g[12], 96)
      4.times do |j|
        h[16 + j], h[23 - j] = bfly(g[16 + j], g[23 - j])
        h[31 - j], h[24 + j] = bfly(g[31 - j], g[24 + j])
      end
      4.times do |j|
        h[36 + j], h[59 - j] = rot(g[36 + j], g[59 - j], 112)
        h[40 + j], h[55 - j] = rot(g[40 + j], g[55 - j], 80)
      end

      # Stage 8
      p = h
      8.times { |j| p[j], p[15 - j] = bfly(h[j], h[15 - j]) }
      4.times { |j| p[20 + j], p[27 - j] = rot(h[20 + j], h[27 - j], 96) }
      8.times do |j|
        p[32 + j], p[47 - j] = bfly(h[32 + j], h[47 - j])
        p[63 - j], p[48 + j] = bfly(h[63 - j], h[48 + j])
      end

      # Stage 9
      q = p
      16.times { |j| q[j], q[31 - j] = bfly(p[j], p[31 - j]) }
      8.times { |j| q[40 + j], q[55 - j] = rot(p[40 + j], p[55 - j], 96) }

      # Stage 10
      32.times do |j|
        t[j * stride] = clip16(q[j] + q[63 - j])
        t[(63 - j) * stride] = clip16(q[j] - q[63 - j])
      end
    end

    # --- 1D IADST (4, 8, 16) per AV1 Spec Section 7.13.2.6-8 ---
    def self.iadst4(t : Pointer(Int32), stride : Int32) : Nil
      sin0 = 1321_i64
      sin1 = 2482_i64
      sin2 = 3344_i64
      sin3 = 3803_i64

      x0 = t[0 * stride].to_i64
      x1 = t[1 * stride].to_i64
      x2 = t[2 * stride].to_i64
      x3 = t[3 * stride].to_i64

      s0 = sin0 * x0
      s1 = sin1 * x0
      s2 = sin2 * x1
      s3 = sin3 * x2
      s4 = sin0 * x2
      s5 = sin1 * x3
      s6 = sin3 * x3
      s7 = x0 - x2 + x3

      s0 = s0 + s3 + s5
      s1 = s1 - s4 - s6
      s3 = s2
      s2 = sin2 * s7

      x0_out = s0 + s3
      x1_out = s1 + s3
      x2_out = s2
      x3_out = s0 + s1 - s3

      t[0 * stride] = clip16(((x0_out + 2048_i64) >> 12).to_i32)
      t[1 * stride] = clip16(((x1_out + 2048_i64) >> 12).to_i32)
      t[2 * stride] = clip16(((x2_out + 2048_i64) >> 12).to_i32)
      t[3 * stride] = clip16(((x3_out + 2048_i64) >> 12).to_i32)
    end

    def self.iadst8(t : Pointer(Int32), stride : Int32) : Nil
      in0 = t[0 * stride].to_i64; in1 = t[1 * stride].to_i64
      in2 = t[2 * stride].to_i64; in3 = t[3 * stride].to_i64
      in4 = t[4 * stride].to_i64; in5 = t[5 * stride].to_i64
      in6 = t[6 * stride].to_i64; in7 = t[7 * stride].to_i64

      t0a = ((4076 * in7 + 401 * in0 + 2048) >> 12).to_i32
      t1a = ((401 * in7 - 4076 * in0 + 2048) >> 12).to_i32
      t2a = ((3612 * in5 + 1931 * in2 + 2048) >> 12).to_i32
      t3a = ((1931 * in5 - 3612 * in2 + 2048) >> 12).to_i32
      t4a = ((2598 * in3 + 3166 * in4 + 2048) >> 12).to_i32
      t5a = ((3166 * in3 - 2598 * in4 + 2048) >> 12).to_i32
      t6a = ((1189 * in1 + 3920 * in6 + 2048) >> 12).to_i32
      t7a = ((3920 * in1 - 1189 * in6 + 2048) >> 12).to_i32

      t0 = clip16(t0a + t4a); t1 = clip16(t1a + t5a)
      t2 = clip16(t2a + t6a); t3 = clip16(t3a + t7a)
      t4 = clip16(t0a - t4a); t5 = clip16(t1a - t5a)
      t6 = clip16(t2a - t6a); t7 = clip16(t3a - t7a)

      t4a = ((3784 * t4.to_i64 + 1567 * t5.to_i64 + 2048) >> 12).to_i32
      t5a = ((1567 * t4.to_i64 - 3784 * t5.to_i64 + 2048) >> 12).to_i32
      t6a = ((3784 * t7.to_i64 - 1567 * t6.to_i64 + 2048) >> 12).to_i32
      t7a = ((1567 * t7.to_i64 + 3784 * t6.to_i64 + 2048) >> 12).to_i32

      t[0 * stride] = clip16(t0 + t2)
      t[7 * stride] = -clip16(t1 + t3)
      t2 = clip16(t0 - t2)
      t3 = clip16(t1 - t3)
      t[1 * stride] = -clip16(t4a + t6a)
      t[6 * stride] = clip16(t5a + t7a)
      t6 = clip16(t4a - t6a)
      t7 = clip16(t5a - t7a)

      t[3 * stride] = -(((t2.to_i64 + t3.to_i64) * 2896 + 2048) >> 12).to_i32
      t[4 * stride] = (((t2.to_i64 - t3.to_i64) * 2896 + 2048) >> 12).to_i32
      t[2 * stride] = (((t6.to_i64 + t7.to_i64) * 2896 + 2048) >> 12).to_i32
      t[5 * stride] = -(((t6.to_i64 - t7.to_i64) * 2896 + 2048) >> 12).to_i32
    end

    def self.iadst16(t : Pointer(Int32), stride : Int32) : Nil
      in0 = t[0 * stride].to_i64; in1 = t[1 * stride].to_i64
      in2 = t[2 * stride].to_i64; in3 = t[3 * stride].to_i64
      in4 = t[4 * stride].to_i64; in5 = t[5 * stride].to_i64
      in6 = t[6 * stride].to_i64; in7 = t[7 * stride].to_i64
      in8 = t[8 * stride].to_i64; in9 = t[9 * stride].to_i64
      in10 = t[10 * stride].to_i64; in11 = t[11 * stride].to_i64
      in12 = t[12 * stride].to_i64; in13 = t[13 * stride].to_i64
      in14 = t[14 * stride].to_i64; in15 = t[15 * stride].to_i64

      t0 = ((in15 * 4091 + in0 * 201 + 2048) >> 12).to_i32
      t1 = ((in15 * 201 - in0 * 4091 + 2048) >> 12).to_i32
      t2 = ((in13 * 3973 + in2 * 995 + 2048) >> 12).to_i32
      t3 = ((in13 * 995 - in2 * 3973 + 2048) >> 12).to_i32
      t4 = ((in11 * 3703 + in4 * 1751 + 2048) >> 12).to_i32
      t5 = ((in11 * 1751 - in4 * 3703 + 2048) >> 12).to_i32
      t6 = ((in9 * 3290 + in6 * 2440 + 2048) >> 12).to_i32
      t7 = ((in9 * 2440 - in6 * 3290 + 2048) >> 12).to_i32
      t8 = ((in7 * 2751 + in8 * 3035 + 2048) >> 12).to_i32
      t9 = ((in7 * 3035 - in8 * 2751 + 2048) >> 12).to_i32
      t10 = ((in5 * 2106 + in10 * 3513 + 2048) >> 12).to_i32
      t11 = ((in5 * 3513 - in10 * 2106 + 2048) >> 12).to_i32
      t12 = ((in3 * 1380 + in12 * 3857 + 2048) >> 12).to_i32
      t13 = ((in3 * 3857 - in12 * 1380 + 2048) >> 12).to_i32
      t14 = ((in1 * 601 + in14 * 4052 + 2048) >> 12).to_i32
      t15 = ((in1 * 4052 - in14 * 601 + 2048) >> 12).to_i32

      t0a = clip16(t0 + t8); t1a = clip16(t1 + t9)
      t2a = clip16(t2 + t10); t3a = clip16(t3 + t11)
      t4a = clip16(t4 + t12); t5a = clip16(t5 + t13)
      t6a = clip16(t6 + t14); t7a = clip16(t7 + t15)
      t8a = clip16(t0 - t8); t9a = clip16(t1 - t9)
      t10a = clip16(t2 - t10); t11a = clip16(t3 - t11)
      t12a = clip16(t4 - t12); t13a = clip16(t5 - t13)
      t14a = clip16(t6 - t14); t15a = clip16(t7 - t15)

      t8 = ((t8a.to_i64 * 4017 + t9a.to_i64 * 799 + 2048) >> 12).to_i32
      t9 = ((t8a.to_i64 * 799 - t9a.to_i64 * 4017 + 2048) >> 12).to_i32
      t10 = ((t10a.to_i64 * 2276 + t11a.to_i64 * 3406 + 2048) >> 12).to_i32
      t11 = ((t10a.to_i64 * 3406 - t11a.to_i64 * 2276 + 2048) >> 12).to_i32
      t12 = ((t13a.to_i64 * 4017 - t12a.to_i64 * 799 + 2048) >> 12).to_i32
      t13 = ((t13a.to_i64 * 799 + t12a.to_i64 * 4017 + 2048) >> 12).to_i32
      t14 = ((t15a.to_i64 * 2276 - t14a.to_i64 * 3406 + 2048) >> 12).to_i32
      t15 = ((t15a.to_i64 * 3406 + t14a.to_i64 * 2276 + 2048) >> 12).to_i32

      t0 = clip16(t0a + t4a); t1 = clip16(t1a + t5a)
      t2 = clip16(t2a + t6a); t3 = clip16(t3a + t7a)
      t4 = clip16(t0a - t4a); t5 = clip16(t1a - t5a)
      t6 = clip16(t2a - t6a); t7 = clip16(t3a - t7a)
      t8a = clip16(t8 + t12); t9a = clip16(t9 + t13)
      t10a = clip16(t10 + t14); t11a = clip16(t11 + t15)
      t12a = clip16(t8 - t12); t13a = clip16(t9 - t13)
      t14a = clip16(t10 - t14); t15a = clip16(t11 - t15)

      t4a = ((t4.to_i64 * 3784 + t5.to_i64 * 1567 + 2048) >> 12).to_i32
      t5a = ((t4.to_i64 * 1567 - t5.to_i64 * 3784 + 2048) >> 12).to_i32
      t6a = ((t7.to_i64 * 3784 - t6.to_i64 * 1567 + 2048) >> 12).to_i32
      t7a = ((t7.to_i64 * 1567 + t6.to_i64 * 3784 + 2048) >> 12).to_i32
      t12 = ((t12a.to_i64 * 3784 + t13a.to_i64 * 1567 + 2048) >> 12).to_i32
      t13 = ((t12a.to_i64 * 1567 - t13a.to_i64 * 3784 + 2048) >> 12).to_i32
      t14 = ((t15a.to_i64 * 3784 - t14a.to_i64 * 1567 + 2048) >> 12).to_i32
      t15 = ((t15a.to_i64 * 1567 + t14a.to_i64 * 3784 + 2048) >> 12).to_i32

      t[0 * stride] = clip16(t0 + t2)
      t[15 * stride] = -clip16(t1 + t3)
      t2a = clip16(t0 - t2); t3a = clip16(t1 - t3)
      t[3 * stride] = -clip16(t4a + t6a)
      t[12 * stride] = clip16(t5a + t7a)
      t6 = clip16(t4a - t6a); t7 = clip16(t5a - t7a)
      t[1 * stride] = -clip16(t8a + t10a)
      t[14 * stride] = clip16(t9a + t11a)
      t10 = clip16(t8a - t10a); t11 = clip16(t9a - t11a)
      t[2 * stride] = clip16(t12 + t14)
      t[13 * stride] = -clip16(t13 + t15)
      t14a = clip16(t12 - t14); t15a = clip16(t13 - t15)

      t[7 * stride] = -(((t2a.to_i64 + t3a.to_i64) * 2896 + 2048) >> 12).to_i32
      t[8 * stride] = (((t2a.to_i64 - t3a.to_i64) * 2896 + 2048) >> 12).to_i32
      t[4 * stride] = (((t6.to_i64 + t7.to_i64) * 2896 + 2048) >> 12).to_i32
      t[11 * stride] = -(((t6.to_i64 - t7.to_i64) * 2896 + 2048) >> 12).to_i32
      t[6 * stride] = (((t10.to_i64 + t11.to_i64) * 2896 + 2048) >> 12).to_i32
      t[9 * stride] = -(((t10.to_i64 - t11.to_i64) * 2896 + 2048) >> 12).to_i32
      t[5 * stride] = -(((t14a.to_i64 + t15a.to_i64) * 2896 + 2048) >> 12).to_i32
      t[10 * stride] = (((t14a.to_i64 - t15a.to_i64) * 2896 + 2048) >> 12).to_i32
    end

    # --- 1D FLIPADST (4, 8, 16): IADST followed by reversal ---
    def self.iflipadst4(t : Pointer(Int32), stride : Int32) : Nil
      iadst4(t, stride)
      t[0 * stride], t[3 * stride] = t[3 * stride], t[0 * stride]
      t[1 * stride], t[2 * stride] = t[2 * stride], t[1 * stride]
    end

    def self.iflipadst8(t : Pointer(Int32), stride : Int32) : Nil
      iadst8(t, stride)
      4.times do |i|
        t[i * stride], t[(7 - i) * stride] = t[(7 - i) * stride], t[i * stride]
      end
    end

    def self.iflipadst16(t : Pointer(Int32), stride : Int32) : Nil
      iadst16(t, stride)
      8.times do |i|
        t[i * stride], t[(15 - i) * stride] = t[(15 - i) * stride], t[i * stride]
      end
    end

    # --- 1D Identity Transform (AV1 Spec Section 7.13.2.10) ---
    def self.iidtx4(t : Pointer(Int32), stride : Int32) : Nil
      4.times do |i|
        t[i * stride] = clip16(((t[i * stride].to_i64 * 5793_i64 + 2048_i64) >> 12).to_i32)
      end
    end

    def self.iidtx8(t : Pointer(Int32), stride : Int32) : Nil
      8.times do |i|
        t[i * stride] = clip16(t[i * stride] * 2)
      end
    end

    def self.iidtx16(t : Pointer(Int32), stride : Int32) : Nil
      16.times do |i|
        t[i * stride] = clip16(((t[i * stride].to_i64 * 5793_i64 + 1024_i64) >> 11).to_i32)
      end
    end

    def self.iidtx32(t : Pointer(Int32), stride : Int32) : Nil
      32.times do |i|
        t[i * stride] = clip16(t[i * stride] * 4)
      end
    end

    # --- 1D 4x4 Walsh-Hadamard Transform (for lossless) ---
    def self.iwht4(t : Pointer(Int32), stride : Int32) : Nil
      a = t[0 * stride]
      c = t[1 * stride]
      d = t[2 * stride]
      b = t[3 * stride]
      a += c
      d -= b
      e = (a - d) >> 1
      b = e - b
      c = e - c
      a -= b
      d += c
      t[0 * stride] = a
      t[1 * stride] = b
      t[2 * stride] = c
      t[3 * stride] = d
    end

    # Dispatch 1D transform of length `n` (4, 8, 16, 32, 64)
    private def self.apply_1d(t : Pointer(Int32), stride : Int32, n : Int32, kind : Int32) : Nil
      case kind
      when TX1D_DCT
        case n
        when  4 then idct4(t, stride)
        when  8 then idct8(t, stride)
        when 16 then idct16_spec(t, stride)
        when 32 then idct32(t, stride)
        when 64 then idct64(t, stride)
        end
      when TX1D_ADST
        case n
        when  4 then iadst4(t, stride)
        when  8 then iadst8(t, stride)
        when 16 then iadst16(t, stride)
        end
      when TX1D_FLIPADST
        case n
        when  4 then iflipadst4(t, stride)
        when  8 then iflipadst8(t, stride)
        when 16 then iflipadst16(t, stride)
        end
      when TX1D_IDTX
        case n
        when  4 then iidtx4(t, stride)
        when  8 then iidtx8(t, stride)
        when 16 then iidtx16(t, stride)
        when 32 then iidtx32(t, stride)
        end
      end
    end

    # Applies 2D inverse transform to `coeffs` (in raster order of size `sw * sh`,
    # where `sw = min(w, 32)`, `sh = min(h, 32)`, indexed `y * sw + x`)
    # and adds the residual directly into `dst` (8-bit pixels with `dst_stride`).
    def self.inverse_transform_add(
      coeffs : Pointer(Int32),
      tx_size : Int32,
      tx_type : Int32,
      lossless : Bool,
      dst : Pointer(UInt8),
      dst_stride : Int32,
      tmp : Pointer(Int32),
    ) : Nil
      if lossless
        # 4x4 WHT
        4.times do |y|
          4.times { |x| tmp[y * 4 + x] = coeffs[y * 4 + x] >> 2 }
          iwht4(tmp + y * 4, 1)
        end
        4.times { |x| iwht4(tmp + x, 4) }
        4.times do |y|
          row = dst + y * dst_stride
          4.times do |x|
            row[x] = clip_u8(row[x].to_i32 + tmp[y * 4 + x])
          end
        end
        return
      end

      w = TX_WIDTH[tx_size]
      h = TX_HEIGHT[tx_size]
      lw = TX_WIDTH_LOG2[tx_size]
      lh = TX_HEIGHT_LOG2[tx_size]
      sw = w < 32 ? w : 32
      sh = h < 32 ? h : 32
      is_rect2 = (lw - lh).abs == 1
      row_kind, col_kind = TX_TYPE_TO_1D[tx_type]
      shift = ROW_SHIFT[tx_size]
      rnd = shift > 0 ? (1 << (shift - 1)) : 0

      # Zero out tmp[0...(w * h)]
      # Note: rows sh...h are zero before column transform
      (w * h).times { |i| tmp[i] = 0 }

      # Step 1: Copy (with rect2 scaling) and run horizontal (row) 1D transform on 0...sh
      sh.times do |y|
        row_dst = tmp + y * w
        row_src = coeffs + y * sw
        if is_rect2
          sw.times do |x|
            row_dst[x] = (row_src[x] * 181 + 128) >> 8
          end
        else
          sw.times do |x|
            row_dst[x] = row_src[x]
          end
        end
        apply_1d(row_dst, 1, w, row_kind)
      end

      # Step 2: Shift and clip intermediate values
      total_sh = w * sh
      if shift > 0
        total_sh.times do |i|
          tmp[i] = clip16((tmp[i] + rnd) >> shift)
        end
      end

      # Step 3: Run vertical (column) 1D transform on all `w` columns
      w.times do |x|
        apply_1d(tmp + x, w, h, col_kind)
      end

      # Step 4: Final round2(..., 4) and add to dst
      h.times do |y|
        row = dst + y * dst_stride
        trow = tmp + y * w
        w.times do |x|
          row[x] = clip_u8(row[x].to_i32 + ((trow[x] + 8) >> 4))
        end
      end
    end
  end
end
