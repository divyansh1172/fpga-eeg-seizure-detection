/*
 * Course: EE2000 Signal Processing, Fall 2026, IIT Hyderabad
 * Module: dwt_level
 * Purpose: Single-level Daubechies-4 (db4) analysis filter bank and dyadic decimator.
 *          8-cycle serial MAC using 2 DSP48E1 slices per level.
 *          Per-channel history is stored in synchronous-only 1D arrays so synthesis
 *          infers distributed RAM instead of 12,320 discrete async-reset flip-flops.
 */

`timescale 1ns / 1ps

module dwt_level #(
    parameter DATA_WIDTH   = 16,
    parameter NUM_CHANNELS = 22
)(
    input  wire                          clk,
    input  wire                          rst_n,
    input  wire                          reset_state,
    input  wire                          in_valid,
    input  wire [4:0]                    ch_in,
    input  wire signed [DATA_WIDTH-1:0]  data_in,

    output reg                           out_valid,
    output reg  [4:0]                    ch_out,
    output reg  signed [DATA_WIDTH-1:0]  approx_out,
    output reg  signed [DATA_WIDTH-1:0]  detail_out,
    output reg                           drop_err
);

    // Exact standard 8-tap db4 decomposition filter coefficients in Q15 format
    function signed [15:0] get_h;
        input [2:0] idx;
        case (idx)
            3'd0: get_h = 16'shFEA5; //   -347
            3'd1: get_h = 16'sh0436; //   1078
            3'd2: get_h = 16'sh03F3; //   1011
            3'd3: get_h = 16'shE80F; //  -6129
            3'd4: get_h = 16'shFC6B; //   -917
            3'd5: get_h = 16'sh50C1; //  20673
            3'd6: get_h = 16'sh5B80; //  23424
            3'd7: get_h = 16'sh1D7D; //   7549
        endcase
    endfunction

    function signed [15:0] get_g;
        input [2:0] idx;
        case (idx)
            3'd0: get_g = 16'sh1D7D; //   7549
            3'd1: get_g = 16'shA480; // -23424
            3'd2: get_g = 16'sh50C1; //  20673
            3'd3: get_g = 16'sh0395; //    917
            3'd4: get_g = 16'shE80F; //  -6129
            3'd5: get_g = 16'shFC0D; //  -1011
            3'd6: get_g = 16'sh0436; //   1078
            3'd7: get_g = 16'sh015B; //    347
        endcase
    endfunction

    // Per-channel sample history as 7 synchronous-only 1D RAM arrays (distributed LUTRAM)
    (* ram_style = "distributed" *) reg signed [DATA_WIDTH-1:0] hist_0 [0:NUM_CHANNELS-1];
    (* ram_style = "distributed" *) reg signed [DATA_WIDTH-1:0] hist_1 [0:NUM_CHANNELS-1];
    (* ram_style = "distributed" *) reg signed [DATA_WIDTH-1:0] hist_2 [0:NUM_CHANNELS-1];
    (* ram_style = "distributed" *) reg signed [DATA_WIDTH-1:0] hist_3 [0:NUM_CHANNELS-1];
    (* ram_style = "distributed" *) reg signed [DATA_WIDTH-1:0] hist_4 [0:NUM_CHANNELS-1];
    (* ram_style = "distributed" *) reg signed [DATA_WIDTH-1:0] hist_5 [0:NUM_CHANNELS-1];
    (* ram_style = "distributed" *) reg signed [DATA_WIDTH-1:0] hist_6 [0:NUM_CHANNELS-1];

    integer c;
    initial begin
        for (c = 0; c < NUM_CHANNELS; c = c + 1) begin
            hist_0[c] = {DATA_WIDTH{1'b0}};
            hist_1[c] = {DATA_WIDTH{1'b0}};
            hist_2[c] = {DATA_WIDTH{1'b0}};
            hist_3[c] = {DATA_WIDTH{1'b0}};
            hist_4[c] = {DATA_WIDTH{1'b0}};
            hist_5[c] = {DATA_WIDTH{1'b0}};
            hist_6[c] = {DATA_WIDTH{1'b0}};
        end
    end

    // Per-channel decimation phase (1 bit per channel)
    reg [NUM_CHANNELS-1:0] phase_ram;

    // Sequential clear sweep control
    reg [4:0] clear_idx;
    reg       clearing;

    // FSM States
    localparam S_IDLE = 2'd0;
    localparam S_CALC = 2'd1;
    localparam S_OUT  = 2'd2;

    reg [1:0]  state;
    reg [2:0]  tap_idx;
    reg [4:0]  active_ch;

    // Working tap buffer for currently active calculation
    reg signed [DATA_WIDTH-1:0] tap_buf [0:7];

    // 36-bit accumulators for serial MAC
    reg signed [35:0] acc_h;
    reg signed [35:0] acc_g;

    wire signed [15:0] cur_x = tap_buf[tap_idx];
    wire signed [15:0] cur_h = get_h(tap_idx);
    wire signed [15:0] cur_g = get_g(tap_idx);

    wire signed [31:0] prod_h = cur_x * cur_h;
    wire signed [31:0] prod_g = cur_x * cur_g;

    function signed [15:0] sat16;
        input signed [20:0] val;
        begin
            if (val > 21'sd32767)
                sat16 = 16'sd32767;
            else if (val < -21'sd32768)
                sat16 = -16'sd32768;
            else
                sat16 = val[15:0];
        end
    endfunction

    wire signed [20:0] round_h = (acc_h + 36'sd16384) >>> 15;
    wire signed [20:0] round_g = (acc_g + 36'sd16384) >>> 15;

    wire accept_sample = (state == S_IDLE) && in_valid && (ch_in < NUM_CHANNELS) && !clearing && !reset_state;

    // Synchronous-only RAM updates (no async reset so Vivado infers distributed RAM)
    always @(posedge clk) begin
        if (clearing) begin
            hist_0[clear_idx] <= {DATA_WIDTH{1'b0}};
            hist_1[clear_idx] <= {DATA_WIDTH{1'b0}};
            hist_2[clear_idx] <= {DATA_WIDTH{1'b0}};
            hist_3[clear_idx] <= {DATA_WIDTH{1'b0}};
            hist_4[clear_idx] <= {DATA_WIDTH{1'b0}};
            hist_5[clear_idx] <= {DATA_WIDTH{1'b0}};
            hist_6[clear_idx] <= {DATA_WIDTH{1'b0}};
        end else if (accept_sample) begin
            hist_6[ch_in] <= hist_5[ch_in];
            hist_5[ch_in] <= hist_4[ch_in];
            hist_4[ch_in] <= hist_3[ch_in];
            hist_3[ch_in] <= hist_2[ch_in];
            hist_2[ch_in] <= hist_1[ch_in];
            hist_1[ch_in] <= hist_0[ch_in];
            hist_0[ch_in] <= data_in;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            phase_ram   <= {NUM_CHANNELS{1'b0}};
            clear_idx   <= 5'd0;
            clearing    <= 1'b0;
            state       <= S_IDLE;
            tap_idx     <= 3'd0;
            active_ch   <= 5'd0;
            acc_h       <= 36'd0;
            acc_g       <= 36'd0;
            out_valid   <= 1'b0;
            ch_out      <= 5'd0;
            approx_out  <= {DATA_WIDTH{1'b0}};
            detail_out  <= {DATA_WIDTH{1'b0}};
            drop_err    <= 1'b0;
        end else begin
            out_valid <= 1'b0;

            if (reset_state) begin
                clearing  <= 1'b1;
                clear_idx <= 5'd0;
                phase_ram <= {NUM_CHANNELS{1'b0}};
                state     <= S_IDLE;
                drop_err  <= 1'b0;
            end else begin
                // Wait 22 cycles after reset_state before driving in_valid; keep drop_err active so no drop is silent
                if (in_valid && !accept_sample) begin
                    drop_err <= 1'b1;
                end
                if (clearing) begin
                    if (clear_idx == NUM_CHANNELS - 1)
                        clearing <= 1'b0;
                    else
                        clear_idx <= clear_idx + 1'b1;
                end

                case (state)
                    S_IDLE: begin
                        if (accept_sample) begin
                            phase_ram[ch_in] <= ~phase_ram[ch_in];

                            tap_buf[0] <= data_in;
                            tap_buf[1] <= hist_0[ch_in];
                            tap_buf[2] <= hist_1[ch_in];
                            tap_buf[3] <= hist_2[ch_in];
                            tap_buf[4] <= hist_3[ch_in];
                            tap_buf[5] <= hist_4[ch_in];
                            tap_buf[6] <= hist_5[ch_in];
                            tap_buf[7] <= hist_6[ch_in];

                            if (phase_ram[ch_in] == 1'b1) begin
                                active_ch <= ch_in;
                                tap_idx   <= 3'd0;
                                state     <= S_CALC;
                            end
                        end
                    end

                    S_CALC: begin
                        if (tap_idx == 3'd0) begin
                            acc_h   <= {{4{prod_h[31]}}, prod_h};
                            acc_g   <= {{4{prod_g[31]}}, prod_g};
                            tap_idx <= 3'd1;
                        end else begin
                            acc_h <= acc_h + {{4{prod_h[31]}}, prod_h};
                            acc_g <= acc_g + {{4{prod_g[31]}}, prod_g};
                            if (tap_idx == 3'd7) begin
                                state <= S_OUT;
                            end else begin
                                tap_idx <= tap_idx + 1'b1;
                            end
                        end
                    end

                    S_OUT: begin
                        out_valid  <= 1'b1;
                        ch_out     <= active_ch;
                        approx_out <= sat16(round_h);
                        detail_out <= sat16(round_g);
                        state      <= S_IDLE;
                    end

                    default: state <= S_IDLE;
                endcase
            end
        end
    end

endmodule
