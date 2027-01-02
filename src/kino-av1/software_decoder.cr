module Kino::AV1
  # Pure-Crystal AV1 Main Profile (8-bit 4:2:0) software video decoder.
  #
  # Maintains the 8-slot reference frame store, per-reference saved CDFs,
  # global motion / loop-filter / segmentation state, and handles multi-OBU
  # temporal units including hidden (`show_frame = 0`) frames and
  # `show_existing_frame = 1` frames.
  class SoftwareDecoder
    include Constants

    getter sequence_header : SequenceHeader? = nil
    @ref_frames : Array(FrameBuffer?)
    @ref_meta : StaticArray(RefFrameMeta, 8)
    @pending_fh : FullFrameHeader? = nil

    def initialize(@sequence_header : SequenceHeader? = nil)
      @ref_frames = Array(FrameBuffer?).new(NUM_REF_FRAMES, nil)
      @ref_meta = StaticArray(RefFrameMeta, 8).new(RefFrameMeta.new)
    end

    def reset : Nil
      NUM_REF_FRAMES.times do |i|
        @ref_frames[i] = nil
        @ref_meta[i] = RefFrameMeta.new
      end
      @pending_fh = nil
    end

    # Decodes one AV1 temporal unit (packet of OBUs) and returns the displayed
    # `Kino::Video::Frame` (or `nil` if the packet contains no displayable frame).
    def decode_obus(
      obus : Array(OBU),
      *,
      pts : Float64 = 0.0,
      duration : Float64 = 0.0,
      index : Int32 = 0,
      keyframe : Bool = false,
    ) : Kino::Video::Frame?
      shown_frame : Kino::Video::Frame? = nil

      obus.each do |obu|
        case obu.type
        when .sequence_header?
          @sequence_header = SequenceHeader.parse(obu.payload)
        when .frame?
          seq = @sequence_header
          raise Error.new("AV1 software decoder: missing Sequence Header before Frame OBU") unless seq
          frame = decode_frame_obu(obu.payload, seq, pts: pts, duration: duration, index: index, keyframe: keyframe)
          shown_frame = frame if frame
        when .frame_header?
          seq = @sequence_header
          raise Error.new("AV1 software decoder: missing Sequence Header before FrameHeader OBU") unless seq
          fh = parse_frame_header(obu.payload, seq)
          if fh.show_existing_frame
            slot = fh.frame_to_show_map_idx
            if rfb = @ref_frames[slot]
              shown_frame = build_video_frame(rfb, seq, pts: pts, duration: duration, index: index, keyframe: rfb.frame_type.key_frame?)
            end
            @pending_fh = nil
          else
            @pending_fh = fh
          end
        when .tile_group?
          seq = @sequence_header
          fh = @pending_fh
          next unless seq && fh
          tiles = TileGroup.parse(obu.payload, fh)
          frame = decode_tiles_and_finalize(fh, tiles, seq, pts: pts, duration: duration, index: index)
          shown_frame = frame if frame
          @pending_fh = nil
        end
      end

      shown_frame
    end

    private def parse_frame_header(payload : Bytes, seq : SequenceHeader) : FullFrameHeader
      # Peek primary_ref_frame by parsing with ref_meta; if primary_ref_frame != 7 we can re-apply prev state
      # First parse pass gives us primary_ref_frame; for frames without segmentation/lf_delta/gm updates this is already exact
      fh = FullFrameHeader.parse(payload, seq, @ref_meta)
      if !fh.show_existing_frame && fh.primary_ref_frame != PRIMARY_REF_NONE
        slot = fh.ref_frame_idx[fh.primary_ref_frame]
        if prev = @ref_frames[slot]
          # Re-parse with previous frame's saved state so delta updates inherit accurately
          fh = FullFrameHeader.parse(
            payload, seq, @ref_meta,
            prev_gm_params: prev.saved_gm_params,
            prev_lf_ref_deltas: prev.saved_lf_ref_deltas,
            prev_lf_mode_deltas: prev.saved_lf_mode_deltas,
            prev_seg_enabled: prev.saved_seg_enabled,
            prev_seg_data: prev.saved_seg_data,
          )
        end
      end
      fh
    end

    private def decode_frame_obu(
      payload : Bytes,
      seq : SequenceHeader,
      *,
      pts : Float64,
      duration : Float64,
      index : Int32,
      keyframe : Bool,
    ) : Kino::Video::Frame?
      fh = parse_frame_header(payload, seq)
      if fh.show_existing_frame
        slot = fh.frame_to_show_map_idx
        if rfb = @ref_frames[slot]
          return build_video_frame(rfb, seq, pts: pts, duration: duration, index: index, keyframe: rfb.frame_type.key_frame?)
        end
        return nil
      end

      tile_payload = payload[fh.header_bytes..]
      tiles = TileGroup.parse(tile_payload, fh)
      decode_tiles_and_finalize(fh, tiles, seq, pts: pts, duration: duration, index: index)
    end

    private def decode_tiles_and_finalize(
      fh : FullFrameHeader,
      tiles : Array(TileSlice),
      seq : SequenceHeader,
      *,
      pts : Float64,
      duration : Float64,
      index : Int32,
    ) : Kino::Video::Frame?
      if seq.color_config.bit_depth != 8 || seq.color_config.subsampling_x != 1_u8 || seq.color_config.subsampling_y != 1_u8
        raise Error.new("AV1 software decoder currently supports 8-bit 4:2:0 Main profile (got #{seq.color_config.bit_depth}-bit)")
      end

      fb = FrameBuffer.new(fh.frame_width, fh.frame_height)
      fb.order_hint = fh.order_hint
      fb.frame_type = fh.frame_type
      fb.render_width = fh.render_width
      fb.render_height = fh.render_height
      fb.valid = true

      # Record per-ref-name order hints (indexed by LAST_FRAME..ALTREF_FRAME) for temporal MV projection
      (LAST_FRAME..ALTREF_FRAME).each do |rf|
        fb.ref_order_hint[rf] = fh.ref_order_hint[fh.ref_frame_idx[rf - LAST_FRAME]]
      end

      # Initialize base CDF context
      base_cdf = if fh.primary_ref_frame == PRIMARY_REF_NONE
                   CdfContext.new(fh.base_q_idx)
                 else
                   slot = fh.ref_frame_idx[fh.primary_ref_frame]
                   if prev = @ref_frames[slot]
                     if scdf = prev.saved_cdf
                       scdf.clone
                     else
                       CdfContext.new(fh.base_q_idx)
                     end
                   else
                     CdfContext.new(fh.base_q_idx)
                   end
                 end

      # Build temporal motion field for inter frames (if use_ref_frame_mvs)
      mf = fh.frame_is_intra ? nil : MvRefs.setup_motion_field(seq, fh, @ref_frames)

      saved_tile_cdf : CdfContext? = nil
      tiles.each do |tile|
        tile_cdf = tiles.size == 1 ? base_cdf : base_cdf.clone
        td = TileDecoder.new(seq, fh, fb, tile_cdf, tile, @ref_frames, mf)
        td.decode_tile
        if !fh.disable_frame_end_update_cdf && tile.tile_num == fh.context_update_tile_id
          saved_tile_cdf = tile_cdf
        end
      end

      # Save frame-end CDFs (resetting adaptation counts per AV1 Spec Section 7.21)
      if sc = saved_tile_cdf
        sc.reset_counts!
        fb.saved_cdf = sc
      else
        base_cdf.reset_counts!
        fb.saved_cdf = base_cdf
      end

      fb.saved_gm_params = fh.gm_params
      fb.saved_lf_ref_deltas = fh.loop_filter_ref_deltas
      fb.saved_lf_mode_deltas = fh.loop_filter_mode_deltas
      fb.saved_seg_enabled = fh.feature_enabled
      fb.saved_seg_data = fh.feature_data

      # In-loop filters: Deblocking -> CDEF
      LoopFilter.apply(fb, fh)
      CDEF.apply(fb, fh, seq)

      # Update reference frame slots
      NUM_REF_FRAMES.times do |slot|
        if (fh.refresh_frame_flags & (1 << slot)) != 0
          @ref_frames[slot] = fb
          meta = RefFrameMeta.new
          meta.valid = true
          meta.width = fh.frame_width
          meta.height = fh.frame_height
          meta.render_width = fh.render_width
          meta.render_height = fh.render_height
          meta.order_hint = fh.order_hint
          meta.frame_type = fh.frame_type
          @ref_meta[slot] = meta
        end
      end

      return nil unless fh.show_frame
      build_video_frame(fb, seq, pts: pts, duration: duration, index: index, keyframe: fh.keyframe?)
    end

    private def build_video_frame(
      fb : FrameBuffer,
      seq : SequenceHeader,
      *,
      pts : Float64,
      duration : Float64,
      index : Int32,
      keyframe : Bool,
    ) : Kino::Video::Frame
      cc = seq.color_config
      cs = case cc.matrix_coefficients
           when 1_u8       then Kino::Video::ColorSpace::BT709
           when 5_u8, 6_u8 then Kino::Video::ColorSpace::BT601
           when 9_u8       then Kino::Video::ColorSpace::BT2020
           else                 Kino::Video::ColorSpace::BT709
           end
      cr = cc.full_range? ? Kino::Video::ColorRange::Full : Kino::Video::ColorRange::Limited
      fb.to_video_frame(pts: pts, duration: duration, index: index, keyframe: keyframe, color_space: cs, color_range: cr)
    end
  end
end
