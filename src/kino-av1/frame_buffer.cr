module Kino::AV1
  # Holds a single decoded 8-bit 4:2:0 AV1 frame (Y, U, V planes + per-MI metadata
  # needed for in-loop filtering and temporal MV reference by subsequent frames).
  class FrameBuffer
    include Constants

    getter width : Int32
    getter height : Int32
    getter uv_width : Int32
    getter uv_height : Int32
    getter mi_cols : Int32
    getter mi_rows : Int32

    getter y_plane : Bytes
    getter u_plane : Bytes
    getter v_plane : Bytes
    getter y_stride : Int32
    getter uv_stride : Int32

    property order_hint : Int32 = 0
    property frame_type : FrameType = FrameType::KeyFrame
    property render_width : Int32 = 0
    property render_height : Int32 = 0
    property valid : Bool = false

    # Per-64x64 block CDEF index (indexed by `(mi_row >> 4) * cdef_cols + (mi_col >> 4)`)
    getter cdef_cols : Int32
    getter cdef_rows : Int32
    getter cdef_idx : Array(Int8)

    # Per-MI (4x4) arrays for loop filter & temporal MV projection
    getter mi_bsize : Array(UInt8)
    getter mi_skip : Array(UInt8)
    getter mi_is_inter : Array(UInt8)
    getter mi_y_mode : Array(UInt8)
    getter mi_ref0 : Array(Int8)
    getter mi_ref1 : Array(Int8)
    getter mi_mv0_row : Array(Int16)
    getter mi_mv0_col : Array(Int16)
    getter mi_mv1_row : Array(Int16)
    getter mi_mv1_col : Array(Int16)
    getter mi_tx_size : Array(UInt8)    # luma tx_size at each 4x4 MI
    getter mi_uv_tx_size : Array(UInt8) # chroma tx_size at each 4x4 MI
    getter mi_seg_id : Array(UInt8)
    getter mi_delta_lf : Array(StaticArray(Int8, 4))

    # Saved frame-end state for subsequent frames using this slot as primary_ref_frame
    property saved_cdf : CdfContext? = nil
    property saved_gm_params : StaticArray(StaticArray(Int32, 6), 8) = StaticArray(StaticArray(Int32, 6), 8).new(StaticArray[0, 0, 65536, 0, 0, 65536])
    property saved_lf_ref_deltas : StaticArray(Int32, 8) = StaticArray[1, 0, 0, 0, -1, 0, -1, -1]
    property saved_lf_mode_deltas : StaticArray(Int32, 2) = StaticArray[0, 0]
    property saved_seg_enabled : StaticArray(StaticArray(Bool, 8), 8) = StaticArray(StaticArray(Bool, 8), 8).new(StaticArray(Bool, 8).new(false))
    property saved_seg_data : StaticArray(StaticArray(Int32, 8), 8) = StaticArray(StaticArray(Int32, 8), 8).new(StaticArray(Int32, 8).new(0))
    property ref_order_hint : StaticArray(Int32, 8) = StaticArray(Int32, 8).new(0)

    def initialize(@width : Int32, @height : Int32)
      @mi_cols = 2 * ((@width + 7) >> 3)
      @mi_rows = 2 * ((@height + 7) >> 3)
      @uv_width = (@width + 1) >> 1
      @uv_height = (@height + 1) >> 1

      # Pad planes to 128-pixel superblock boundaries so blocks extending past frame edges never overflow
      alloc_w = (@mi_cols * 4 + 127) & ~127
      alloc_h = (@mi_rows * 4 + 127) & ~127
      alloc_uv_w = alloc_w >> 1
      alloc_uv_h = alloc_h >> 1

      @y_stride = alloc_w
      @uv_stride = alloc_uv_w
      @y_plane = Bytes.new(@y_stride * alloc_h, 128_u8)
      @u_plane = Bytes.new(@uv_stride * alloc_uv_h, 128_u8)
      @v_plane = Bytes.new(@uv_stride * alloc_uv_h, 128_u8)

      @cdef_cols = (@mi_cols + 15) >> 4
      @cdef_rows = (@mi_rows + 15) >> 4
      @cdef_idx = Array(Int8).new(@cdef_cols * @cdef_rows, -1_i8)

      n_mi = @mi_cols * @mi_rows
      @mi_bsize = Array(UInt8).new(n_mi, 255_u8)
      @mi_skip = Array(UInt8).new(n_mi, 0_u8)
      @mi_is_inter = Array(UInt8).new(n_mi, 0_u8)
      @mi_y_mode = Array(UInt8).new(n_mi, 0_u8)
      @mi_ref0 = Array(Int8).new(n_mi, 0_i8)
      @mi_ref1 = Array(Int8).new(n_mi, -1_i8)
      @mi_mv0_row = Array(Int16).new(n_mi, 0_i16)
      @mi_mv0_col = Array(Int16).new(n_mi, 0_i16)
      @mi_mv1_row = Array(Int16).new(n_mi, 0_i16)
      @mi_mv1_col = Array(Int16).new(n_mi, 0_i16)
      @mi_tx_size = Array(UInt8).new(n_mi, 0_u8)
      @mi_uv_tx_size = Array(UInt8).new(n_mi, 0_u8)
      @mi_seg_id = Array(UInt8).new(n_mi, 0_u8)
      @mi_delta_lf = Array(StaticArray(Int8, 4)).new(n_mi, StaticArray[0_i8, 0_i8, 0_i8, 0_i8])
    end

    def to_video_frame(
      *,
      pts : Float64 = 0.0,
      duration : Float64 = 0.0,
      index : Int32 = 0,
      keyframe : Bool = false,
      color_space : Kino::Video::ColorSpace = Kino::Video::ColorSpace::BT709,
      color_range : Kino::Video::ColorRange = Kino::Video::ColorRange::Limited,
    ) : Kino::Video::Frame
      # Copy planes so subsequent ref updates never mutate returned frames
      y_copy = Bytes.new(@y_plane.size)
      y_copy.copy_from(@y_plane)
      u_copy = Bytes.new(@u_plane.size)
      u_copy.copy_from(@u_plane)
      v_copy = Bytes.new(@v_plane.size)
      v_copy.copy_from(@v_plane)

      Kino::Video::Frame.new(
        @width,
        @height,
        Kino::Video::PixelFormat::I420,
        [y_copy, u_copy, v_copy],
        [@y_stride, @uv_stride, @uv_stride],
        pts: pts,
        duration: duration,
        index: index,
        keyframe: keyframe,
        color_space: color_space,
        color_range: color_range,
      )
    end
  end
end
