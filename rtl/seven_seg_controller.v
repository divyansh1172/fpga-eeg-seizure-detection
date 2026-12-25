/*
 * Course: EE2000 Signal Processing, Fall 2026, IIT Hyderabad
 * Team: 15
 * Purpose: Multiplexed dual 4-digit common-anode 7-segment display controller for
 *          the RealDigital Boolean Board (Spartan-7 XC7S50).
 *          Display 1 (Left 4 digits):  Streaming playback time in seconds (0000..9999).
 *          Display 0 (Right 4 digits): 'IdLE' normally, or full 4-digit alarm_timestamp
 *          (0000..9999 s) when alarm_active is asserted.
 *          Uses a sequential double-dabble FSM to avoid 8 combinational 16-bit dividers.
 */

`timescale 1ns / 1ps

module seven_seg_controller #(
    parameter CLK_FREQ_HZ = 100000000,
    parameter REFRESH_HZ  = 1000       // 1 kHz multiplexing -> 125 Hz per digit
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire [15:0] playback_time,   // Elapsed streaming time in seconds (0..9999)
    input  wire [15:0] alarm_timestamp, // Playback second when alarm fired (0..9999)
    input  wire        alarm_active,    // 1: Seizure alarm asserted, 0: Normal streaming

    output reg  [7:0]  anode,           // Active-low digit enables
    output reg  [6:0]  seg,             // Active-low cathodes A..G (Display 0, right)
    output reg         dp,              // Active-low decimal point (Display 0)
    output reg  [6:0]  seg1,            // Active-low cathodes A..G (Display 1, left)
    output reg         dp1              // Active-low decimal point (Display 1)
);

    localparam CLKS_PER_DIV = CLK_FREQ_HZ / REFRESH_HZ;

    reg [16:0] clk_div;
    reg [2:0]  digit_idx;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            clk_div   <= 17'd0;
            digit_idx <= 3'd0;
        end else if (clk_div == CLKS_PER_DIV - 1) begin
            clk_div   <= 17'd0;
            digit_idx <= digit_idx + 1'b1;
        end else begin
            clk_div <= clk_div + 1'b1;
        end
    end

    // Sequential double-dabble (shift-add-3) converting playback_time & alarm_timestamp to BCD
    reg        bcd_busy;
    reg        bcd_sel;         // 0: converting playback_time, 1: converting alarm_timestamp
    reg [4:0]  bcd_step;
    reg [15:0] bcd_bin;
    reg [15:0] bcd_shift;
    reg [15:0] bcd_time_reg;
    reg [15:0] bcd_alarm_reg;
    reg [15:0] last_time_in;
    reg [15:0] last_alarm_in;

    // One-step add-3 correction before shift
    wire [3:0] d0 = (bcd_shift[3:0]   >= 4'd5) ? (bcd_shift[3:0]   + 4'd3) : bcd_shift[3:0];
    wire [3:0] d1 = (bcd_shift[7:4]   >= 4'd5) ? (bcd_shift[7:4]   + 4'd3) : bcd_shift[7:4];
    wire [3:0] d2 = (bcd_shift[11:8]  >= 4'd5) ? (bcd_shift[11:8]  + 4'd3) : bcd_shift[11:8];
    wire [3:0] d3 = (bcd_shift[15:12] >= 4'd5) ? (bcd_shift[15:12] + 4'd3) : bcd_shift[15:12];
    wire [15:0] bcd_next = {d3[2:0], d2, d1, d0, bcd_bin[15]};

    // Clamp to 9999 (4-digit display ceiling; also keeps 16'hFFFF sentinel unreachable)
    wire [15:0] time_clamped  = (playback_time   > 16'd9999) ? 16'd9999 : playback_time;
    wire [15:0] alarm_clamped = (alarm_timestamp > 16'd9999) ? 16'd9999 : alarm_timestamp;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bcd_busy      <= 1'b0;
            bcd_sel       <= 1'b0;
            bcd_step      <= 5'd0;
            bcd_bin       <= 16'd0;
            bcd_shift     <= 16'd0;
            bcd_time_reg  <= 16'd0;
            bcd_alarm_reg <= 16'd0;
            // Sentinel forces initial conversion after reset even when clamped inputs are 0
            last_time_in  <= 16'hFFFF;
            last_alarm_in <= 16'hFFFF;
        end else if (!bcd_busy) begin
            if (time_clamped != last_time_in) begin
                bcd_busy     <= 1'b1;
                bcd_sel      <= 1'b0;
                bcd_step     <= 5'd0;
                bcd_bin      <= time_clamped;
                bcd_shift    <= 16'd0;
                last_time_in <= time_clamped;
            end else if (alarm_clamped != last_alarm_in) begin
                bcd_busy      <= 1'b1;
                bcd_sel       <= 1'b1;
                bcd_step      <= 5'd0;
                bcd_bin       <= alarm_clamped;
                bcd_shift     <= 16'd0;
                last_alarm_in <= alarm_clamped;
            end
        end else begin
            bcd_shift <= bcd_next;
            bcd_bin   <= {bcd_bin[14:0], 1'b0};
            if (bcd_step == 5'd15) begin
                bcd_busy <= 1'b0;
                if (bcd_sel == 1'b0)
                    bcd_time_reg  <= bcd_next;
                else
                    bcd_alarm_reg <= bcd_next;
            end else begin
                bcd_step <= bcd_step + 1'b1;
            end
        end
    end

    function [6:0] encode_char;
        input [4:0] val;
        begin
            case (val)
                5'd0:  encode_char = 7'b1000000; // 0
                5'd1:  encode_char = 7'b1111001; // 1
                5'd2:  encode_char = 7'b0100100; // 2
                5'd3:  encode_char = 7'b0110000; // 3
                5'd4:  encode_char = 7'b0011001; // 4
                5'd5:  encode_char = 7'b0010010; // 5
                5'd6:  encode_char = 7'b0000010; // 6
                5'd7:  encode_char = 7'b1111000; // 7
                5'd8:  encode_char = 7'b0000000; // 8
                5'd9:  encode_char = 7'b0010000; // 9
                5'd10: encode_char = 7'b1111001; // 'I'
                5'd11: encode_char = 7'b0100001; // 'd'
                5'd12: encode_char = 7'b1000111; // 'L'
                5'd13: encode_char = 7'b0000110; // 'E'
                default: encode_char = 7'b1111111; // Blank
            endcase
        end
    endfunction

    always @(*) begin
        anode = 8'b11111111;
        dp    = 1'b1;
        seg   = 7'b1111111;
        dp1   = 1'b1;
        seg1  = 7'b1111111;

        case (digit_idx)
            // Digits 7..4: Display 1 (playback_time)
            3'd7: begin
                anode = 8'b01111111;
                seg1  = encode_char({1'b0, bcd_time_reg[15:12]});
            end
            3'd6: begin
                anode = 8'b10111111;
                seg1  = encode_char({1'b0, bcd_time_reg[11:8]});
            end
            3'd5: begin
                anode = 8'b11011111;
                seg1  = encode_char({1'b0, bcd_time_reg[7:4]});
            end
            3'd4: begin
                anode = 8'b11101111;
                seg1  = encode_char({1'b0, bcd_time_reg[3:0]});
            end

            // Digits 3..0: Display 0 (full 4-digit alarm_timestamp or "IdLE")
            3'd3: begin
                anode = 8'b11110111;
                seg   = alarm_active ? encode_char({1'b0, bcd_alarm_reg[15:12]}) : encode_char(5'd10);
            end
            3'd2: begin
                anode = 8'b11111011;
                seg   = alarm_active ? encode_char({1'b0, bcd_alarm_reg[11:8]})  : encode_char(5'd11);
            end
            3'd1: begin
                anode = 8'b11111101;
                seg   = alarm_active ? encode_char({1'b0, bcd_alarm_reg[7:4]})   : encode_char(5'd12);
            end
            3'd0: begin
                anode = 8'b11111110;
                seg   = alarm_active ? encode_char({1'b0, bcd_alarm_reg[3:0]})   : encode_char(5'd13);
            end
        endcase
    end

endmodule
