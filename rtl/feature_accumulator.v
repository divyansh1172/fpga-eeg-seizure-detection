/*
 * Course: EE2000 Signal Processing, Fall 2026, IIT Hyderabad
 * Module: feature_accumulator
 * Purpose: Double-buffered (ping-pong) streaming feature accumulator for Energy (E)
 *          and Line-Length (LL) across 22 channels and 4 sub-bands (D3, D4, D5, A5).
 *          Pipelined into 2 stages (Stage 1: RAM read + square, Stage 2: diff/abs +
 *          accumulate + RAM write) to cut the 13-level critical path for 100 MHz timing.
 *          Features are normalized with coefficient-count bit-shifts and rounding,
 *          saturating to [0, 32767].
 */

`timescale 1ns / 1ps

module feature_accumulator #(
    parameter NUM_CHANNELS = 22,
    parameter NUM_SUBBANDS = 4,
    parameter TOTAL_FEATS  = 176, // 22 ch * 4 bands * 2 feats
    parameter DATA_WIDTH   = 16,
    parameter FEAT_WIDTH   = 19
)(
    input  wire                          clk,
    input  wire                          rst_n,
    input  wire                          reset_state,  // Synchronous accumulator zeroing

    input  wire                          coeff_valid,
    input  wire [4:0]                    channel_id,   // 0 .. 21
    input  wire [1:0]                    subband_id,   // 0: D3, 1: D4, 2: D5, 3: A5
    input  wire signed [DATA_WIDTH-1:0]  coeff_in,

    input  wire                          window_sync,

    output reg                           feat_stream_start,
    output reg                           feat_stream_valid,
    output reg  [7:0]                    feat_index,   // 0 .. 175
    output reg  signed [FEAT_WIDTH-1:0]  feat_data,
    output reg                           feat_ready
);

    localparam TOTAL_BINS = NUM_CHANNELS * NUM_SUBBANDS; // 88 bins

    (* ram_style = "distributed" *) reg [37:0]                  energy_b0   [0:TOTAL_BINS-1];
    (* ram_style = "distributed" *) reg [25:0]                  ll_b0       [0:TOTAL_BINS-1];
    (* ram_style = "distributed" *) reg signed [DATA_WIDTH-1:0] prev_b0     [0:TOTAL_BINS-1];
    (* ram_style = "distributed" *) reg                         has_prev_b0 [0:TOTAL_BINS-1];

    (* ram_style = "distributed" *) reg [37:0]                  energy_b1   [0:TOTAL_BINS-1];
    (* ram_style = "distributed" *) reg [25:0]                  ll_b1       [0:TOTAL_BINS-1];
    (* ram_style = "distributed" *) reg signed [DATA_WIDTH-1:0] prev_b1     [0:TOTAL_BINS-1];
    (* ram_style = "distributed" *) reg                         has_prev_b1 [0:TOTAL_BINS-1];

    integer init_i;
    initial begin
        for (init_i = 0; init_i < TOTAL_BINS; init_i = init_i + 1) begin
            energy_b0[init_i]   = 38'd0;
            ll_b0[init_i]       = 26'd0;
            prev_b0[init_i]     = {DATA_WIDTH{1'b0}};
            has_prev_b0[init_i] = 1'b0;

            energy_b1[init_i]   = 38'd0;
            ll_b1[init_i]       = 26'd0;
            prev_b1[init_i]     = {DATA_WIDTH{1'b0}};
            has_prev_b1[init_i] = 1'b0;
        end
    end

    reg active_buf;
    reg stream_buf;
    reg sync_pending;

    wire [6:0] cur_bin = (channel_id * NUM_SUBBANDS) + subband_id;
    wire       in_fire = coeff_valid && (cur_bin < TOTAL_BINS);

    reg [6:0] clear_bin_idx;
    reg       clearing;

    // Stage 1 pipeline registers (break RAM read -> abs_diff -> add -> RAM write path)
    reg                         p_valid;
    reg                         p_buf;
    reg [6:0]                   p_bin;
    reg signed [DATA_WIDTH-1:0] p_coeff;
    reg [31:0]                  p_sq_coeff;
    reg [37:0]                  p_e_cur;
    reg [25:0]                  p_ll_cur;
    reg signed [DATA_WIDTH-1:0] p_prev;
    reg                         p_has_prev;

    // Stage 2 arithmetic (purely from registered Stage 1 values)
    wire signed [16:0] diff_17     = {p_coeff[15], p_coeff} - {p_prev[15], p_prev};
    wire signed [16:0] abs_diff_17 = (diff_17 < 0) ? -diff_17 : diff_17;
    wire [15:0]        abs_diff    = abs_diff_17[15:0];
    wire [37:0]        p_e_next    = p_e_cur + p_sq_coeff;
    wire [25:0]        p_ll_next   = p_has_prev ? (p_ll_cur + abs_diff) : p_ll_cur;

    // Active-bank async read (continuous assigns outside @* to avoid array sensitivity warnings)
    wire [37:0]                  ram_e_cur    = (active_buf == 1'b0) ? energy_b0[cur_bin]   : energy_b1[cur_bin];
    wire [25:0]                  ram_ll_cur   = (active_buf == 1'b0) ? ll_b0[cur_bin]       : ll_b1[cur_bin];
    wire signed [DATA_WIDTH-1:0] ram_prev_cur = (active_buf == 1'b0) ? prev_b0[cur_bin]     : prev_b1[cur_bin];
    wire                         ram_has_cur  = (active_buf == 1'b0) ? has_prev_b0[cur_bin] : has_prev_b1[cur_bin];

    // Back-to-back same-bin forwarding from Stage 2
    wire                         same_bin_haz = p_valid && (p_buf == active_buf) && (p_bin == cur_bin);
    wire [37:0]                  fwd_e_cur    = same_bin_haz ? p_e_next  : ram_e_cur;
    wire [25:0]                  fwd_ll_cur   = same_bin_haz ? p_ll_next : ram_ll_cur;
    wire signed [DATA_WIDTH-1:0] fwd_prev_cur = same_bin_haz ? p_coeff   : ram_prev_cur;
    wire                         fwd_has_cur  = same_bin_haz ? 1'b1      : ram_has_cur;

    wire [31:0] sq_coeff_in = $signed(coeff_in) * $signed(coeff_in);

    // Stream FSM states
    localparam S_IDLE   = 2'b00;
    localparam S_START  = 2'b01;
    localparam S_STREAM = 2'b10;
    reg [1:0] stream_state;

    // Bounds-guarded next feature address (prevents OOB index 88 when feat_index == 175)
    wire       has_next_feat     = (feat_index < (TOTAL_FEATS - 1));
    wire [6:0] stream_bin_next   = has_next_feat ? ((feat_index + 1'b1) >> 1) : 7'd0;
    wire       stream_is_ll_next = has_next_feat ? ((feat_index + 1'b1) & 1'b1) : 1'b0;

    wire [6:0]  stream_read_addr = (stream_state == S_START) ? 7'd0 : stream_bin_next;
    wire [37:0] stream_r_energy  = (stream_buf == 1'b0) ? energy_b0[stream_read_addr] : energy_b1[stream_read_addr];
    wire [25:0] stream_r_ll      = (stream_buf == 1'b0) ? ll_b0[stream_read_addr]     : ll_b1[stream_read_addr];

    function signed [FEAT_WIDTH-1:0] normalize_feature;
        input [6:0]  b_addr;
        input        is_ll;
        input [37:0] e_raw;
        input [25:0] ll_raw;
        reg [1:0]    sband;
        reg [37:0]   e_round;
        reg [25:0]   ll_round;
        reg [19:0]   e_shift;
        reg [22:0]   ll_shift;
        reg [15:0]   sat_val;
        begin
            sband = b_addr[1:0];
            if (!is_ll) begin
                case (sband)
                    2'd0: e_round = e_raw + 38'd524288; // D3 (Nb=32): shift 20
                    2'd1: e_round = e_raw + 38'd262144; // D4 (Nb=16): shift 19
                    2'd2: e_round = e_raw + 38'd131072; // D5 (Nb=8):  shift 18
                    2'd3: e_round = e_raw + 38'd131072; // A5 (Nb=8):  shift 18
                endcase
                case (sband)
                    2'd0: e_shift = {2'b00, e_round[37:20]};
                    2'd1: e_shift = {1'b0,  e_round[37:19]};
                    2'd2: e_shift = e_round[37:18];
                    2'd3: e_shift = e_round[37:18];
                endcase
                sat_val = (e_shift > 20'd32767) ? 16'sd32767 : e_shift[15:0];
                normalize_feature = { {(FEAT_WIDTH-16){1'b0}}, sat_val };
            end else begin
                case (sband)
                    2'd0: ll_round = ll_raw + 26'd16; // D3 (Nb=31): shift 5
                    2'd1: ll_round = ll_raw + 26'd8;  // D4 (Nb=15): shift 4
                    2'd2: ll_round = ll_raw + 26'd4;  // D5 (Nb=7):  shift 3
                    2'd3: ll_round = ll_raw + 26'd4;  // A5 (Nb=7):  shift 3
                endcase
                case (sband)
                    2'd0: ll_shift = {2'b00, ll_round[25:5]};
                    2'd1: ll_shift = {1'b0,  ll_round[25:4]};
                    2'd2: ll_shift = ll_round[25:3];
                    2'd3: ll_shift = ll_round[25:3];
                endcase
                sat_val = (ll_shift > 23'd32767) ? 16'sd32767 : ll_shift[15:0];
                normalize_feature = { {(FEAT_WIDTH-16){1'b0}}, sat_val };
            end
        end
    endfunction

    // Bank 0 single write port (scalar inputs only — zero array reads inside @*)
    reg        we_b0_e, we_b0_ll, we_b0_pc, we_b0_hp;
    reg [6:0]  waddr_b0;
    reg [37:0] wdata_b0_e;
    reg [25:0] wdata_b0_ll;
    reg signed [DATA_WIDTH-1:0] wdata_b0_pc;
    reg        wdata_b0_hp;

    always @(*) begin
        we_b0_e     = 1'b0;
        we_b0_ll    = 1'b0;
        we_b0_pc    = 1'b0;
        we_b0_hp    = 1'b0;
        waddr_b0    = 7'd0;
        wdata_b0_e  = 38'd0;
        wdata_b0_ll = 26'd0;
        wdata_b0_pc = {DATA_WIDTH{1'b0}};
        wdata_b0_hp = 1'b0;

        if (clearing) begin
            we_b0_e  = 1'b1;
            we_b0_ll = 1'b1;
            we_b0_pc = 1'b1;
            we_b0_hp = 1'b1;
            waddr_b0 = clear_bin_idx;
        end else if (p_valid && (p_buf == 1'b0)) begin
            we_b0_e     = 1'b1;
            we_b0_ll    = 1'b1;
            we_b0_pc    = 1'b1;
            we_b0_hp    = 1'b1;
            waddr_b0    = p_bin;
            wdata_b0_e  = p_e_next;
            wdata_b0_ll = p_ll_next;
            wdata_b0_pc = p_coeff;
            wdata_b0_hp = 1'b1;
        end else if (stream_buf == 1'b0) begin
            if (stream_state == S_START) begin
                we_b0_e    = 1'b1;
                waddr_b0   = 7'd0;
                wdata_b0_e = 38'd0;
            end else if ((stream_state == S_STREAM) && has_next_feat) begin
                if (!stream_is_ll_next) begin
                    we_b0_e    = 1'b1;
                    waddr_b0   = stream_bin_next;
                    wdata_b0_e = 38'd0;
                end else begin
                    we_b0_ll    = 1'b1;
                    we_b0_hp    = 1'b1;
                    waddr_b0    = stream_bin_next;
                    wdata_b0_ll = 26'd0;
                    wdata_b0_hp = 1'b0;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (we_b0_e)  energy_b0[waddr_b0]   <= wdata_b0_e;
        if (we_b0_ll) ll_b0[waddr_b0]       <= wdata_b0_ll;
        if (we_b0_pc) prev_b0[waddr_b0]     <= wdata_b0_pc;
        if (we_b0_hp) has_prev_b0[waddr_b0] <= wdata_b0_hp;
    end

    // Bank 1 single write port (scalar inputs only — zero array reads inside @*)
    reg        we_b1_e, we_b1_ll, we_b1_pc, we_b1_hp;
    reg [6:0]  waddr_b1;
    reg [37:0] wdata_b1_e;
    reg [25:0] wdata_b1_ll;
    reg signed [DATA_WIDTH-1:0] wdata_b1_pc;
    reg        wdata_b1_hp;

    always @(*) begin
        we_b1_e     = 1'b0;
        we_b1_ll    = 1'b0;
        we_b1_pc    = 1'b0;
        we_b1_hp    = 1'b0;
        waddr_b1    = 7'd0;
        wdata_b1_e  = 38'd0;
        wdata_b1_ll = 26'd0;
        wdata_b1_pc = {DATA_WIDTH{1'b0}};
        wdata_b1_hp = 1'b0;

        if (clearing) begin
            we_b1_e  = 1'b1;
            we_b1_ll = 1'b1;
            we_b1_pc = 1'b1;
            we_b1_hp = 1'b1;
            waddr_b1 = clear_bin_idx;
        end else if (p_valid && (p_buf == 1'b1)) begin
            we_b1_e     = 1'b1;
            we_b1_ll    = 1'b1;
            we_b1_pc    = 1'b1;
            we_b1_hp    = 1'b1;
            waddr_b1    = p_bin;
            wdata_b1_e  = p_e_next;
            wdata_b1_ll = p_ll_next;
            wdata_b1_pc = p_coeff;
            wdata_b1_hp = 1'b1;
        end else if (stream_buf == 1'b1) begin
            if (stream_state == S_START) begin
                we_b1_e    = 1'b1;
                waddr_b1   = 7'd0;
                wdata_b1_e = 38'd0;
            end else if ((stream_state == S_STREAM) && has_next_feat) begin
                if (!stream_is_ll_next) begin
                    we_b1_e    = 1'b1;
                    waddr_b1   = stream_bin_next;
                    wdata_b1_e = 38'd0;
                end else begin
                    we_b1_ll    = 1'b1;
                    we_b1_hp    = 1'b1;
                    waddr_b1    = stream_bin_next;
                    wdata_b1_ll = 26'd0;
                    wdata_b1_hp = 1'b0;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (we_b1_e)  energy_b1[waddr_b1]   <= wdata_b1_e;
        if (we_b1_ll) ll_b1[waddr_b1]       <= wdata_b1_ll;
        if (we_b1_pc) prev_b1[waddr_b1]     <= wdata_b1_pc;
        if (we_b1_hp) has_prev_b1[waddr_b1] <= wdata_b1_hp;
    end

    // Pipeline registers, buffer swap, and streaming FSM
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active_buf        <= 1'b0;
            stream_buf        <= 1'b1;
            sync_pending      <= 1'b0;
            p_valid           <= 1'b0;
            p_buf             <= 1'b0;
            p_bin             <= 7'd0;
            p_coeff           <= {DATA_WIDTH{1'b0}};
            p_sq_coeff        <= 32'd0;
            p_e_cur           <= 38'd0;
            p_ll_cur          <= 26'd0;
            p_prev            <= {DATA_WIDTH{1'b0}};
            p_has_prev        <= 1'b0;
            feat_stream_start <= 1'b0;
            feat_stream_valid <= 1'b0;
            feat_index        <= 8'd0;
            feat_data         <= {FEAT_WIDTH{1'b0}};
            feat_ready        <= 1'b0;
            stream_state      <= S_IDLE;
            clearing          <= 1'b0;
            clear_bin_idx     <= 7'd0;
        end else if (reset_state) begin
            clearing          <= 1'b1;
            clear_bin_idx     <= 7'd0;
            sync_pending      <= 1'b0;
            p_valid           <= 1'b0;
            stream_state      <= S_IDLE;
            feat_stream_valid <= 1'b0;
            feat_stream_start <= 1'b0;
            feat_ready        <= 1'b0;
        end else if (clearing) begin
            p_valid <= 1'b0;
            if (clear_bin_idx == TOTAL_BINS - 1)
                clearing <= 1'b0;
            else
                clear_bin_idx <= clear_bin_idx + 1'b1;
        end else begin
            // Stage 1 capture (accept into currently active bank)
            if (in_fire) begin
                p_valid    <= 1'b1;
                p_buf      <= active_buf;
                p_bin      <= cur_bin;
                p_coeff    <= coeff_in;
                p_sq_coeff <= sq_coeff_in;
                p_e_cur    <= fwd_e_cur;
                p_ll_cur   <= fwd_ll_cur;
                p_prev     <= fwd_prev_cur;
                p_has_prev <= fwd_has_cur;
            end else begin
                p_valid <= 1'b0;
            end

            // Delay ping-pong swap until Stage 1/2 are drained AND any active stream is idle
            if ((window_sync || sync_pending) && !in_fire && !p_valid && (stream_state == S_IDLE)) begin
                stream_buf   <= active_buf;
                active_buf   <= ~active_buf;
                stream_state <= S_START;
                sync_pending <= 1'b0;
                feat_ready   <= 1'b0;
            end else if (window_sync && (in_fire || p_valid || (stream_state != S_IDLE))) begin
                sync_pending <= 1'b1;
                feat_ready   <= 1'b0;
            end else if (stream_state != S_STREAM || feat_index != (TOTAL_FEATS - 1)) begin
                feat_ready <= 1'b0;
            end

            case (stream_state)
                S_IDLE: begin
                    feat_stream_start <= 1'b0;
                    feat_stream_valid <= 1'b0;
                    feat_index        <= 8'd0;
                end

                S_START: begin
                    feat_stream_start <= 1'b1;
                    feat_stream_valid <= 1'b1;
                    feat_index        <= 8'd0;
                    feat_ready        <= 1'b0;
                    feat_data         <= normalize_feature(7'd0, 1'b0, stream_r_energy, stream_r_ll);
                    stream_state      <= S_STREAM;
                end

                S_STREAM: begin
                    feat_stream_start <= 1'b0;
                    if (!has_next_feat) begin
                        feat_stream_valid <= 1'b0;
                        feat_ready        <= 1'b1;
                        stream_state      <= S_IDLE;
                    end else begin
                        feat_index <= feat_index + 1'b1;
                        feat_data  <= normalize_feature(
                                          stream_bin_next,
                                          stream_is_ll_next,
                                          stream_r_energy,
                                          stream_r_ll
                                      );
                    end
                end

                default: stream_state <= S_IDLE;
            endcase
        end
    end

endmodule
