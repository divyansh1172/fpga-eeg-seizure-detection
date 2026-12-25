/*
 * Course: EE2000 Signal Processing, Fall 2026, IIT Hyderabad
 * Team: 15
 * Author: Member 4 (Vivado Implementation & Board Demo Lead)
 * Purpose: Testbench for multiplexed 7-segment display controller.
 * AI-assisted: Yes (reviewed by Member 4)
 */

`timescale 1ns / 1ps

module tb_seven_seg_controller;

    reg clk;
    reg rst_n;
    reg [15:0] playback_time;
    reg [15:0] alarm_timestamp;
    reg alarm_active;

    wire [7:0] anode;
    wire [6:0] seg;
    wire dp;
    wire [6:0] seg1;
    wire dp1;

    // Fast refresh divider: 10 clocks per digit slot
    seven_seg_controller #(
        .CLK_FREQ_HZ(100000),
        .REFRESH_HZ(10000)
    ) uut (
        .clk(clk),
        .rst_n(rst_n),
        .playback_time(playback_time),
        .alarm_timestamp(alarm_timestamp),
        .alarm_active(alarm_active),
        .anode(anode),
        .seg(seg),
        .dp(dp),
        .seg1(seg1),
        .dp1(dp1)
    );

    always #5 clk = ~clk;

    // Expected active-low 7-segment encodings {G,F,E,D,C,B,A}
    localparam [6:0] CH_2 = 7'b0100100;
    localparam [6:0] CH_6 = 7'b0000010;
    localparam [6:0] CH_9 = 7'b0010000;
    localparam [6:0] CH_I = 7'b1111001;
    localparam [6:0] CH_d = 7'b0100001;
    localparam [6:0] CH_L = 7'b1000111;
    localparam [6:0] CH_E = 7'b0000110;

    integer failed_tests = 0;
    integer seen_mask = 0;
    reg [6:0] cap_seg  [0:3];
    reg [6:0] cap_seg1 [4:7];
    integer step;

    task scan_all_digits;
        begin
            seen_mask = 0;
            for (step = 0; step < 90; step = step + 1) begin
                @(posedge clk);
                case (anode)
                    8'b11111110: begin cap_seg[0]  = seg;  seen_mask[0] = 1'b1; end
                    8'b11111101: begin cap_seg[1]  = seg;  seen_mask[1] = 1'b1; end
                    8'b11111011: begin cap_seg[2]  = seg;  seen_mask[2] = 1'b1; end
                    8'b11110111: begin cap_seg[3]  = seg;  seen_mask[3] = 1'b1; end
                    8'b11101111: begin cap_seg1[4] = seg1; seen_mask[4] = 1'b1; end
                    8'b11011111: begin cap_seg1[5] = seg1; seen_mask[5] = 1'b1; end
                    8'b10111111: begin cap_seg1[6] = seg1; seen_mask[6] = 1'b1; end
                    8'b01111111: begin cap_seg1[7] = seg1; seen_mask[7] = 1'b1; end
                    default: begin
                        $display("[FAIL] Invalid anode pattern: %b", anode);
                        failed_tests = failed_tests + 1;
                    end
                endcase
            end
            if (seen_mask !== 8'hFF) begin
                $display("[FAIL] Not all 8 anode slots scanned: mask=%b", seen_mask[7:0]);
                failed_tests = failed_tests + 1;
            end
        end
    endtask

    initial begin
        clk = 0;
        rst_n = 0;
        playback_time = 16'd2996;
        alarm_timestamp = 16'd0;
        alarm_active = 0;

        #50;
        rst_n = 1;
        // Allow sequential double-dabble BCD conversion to settle
        repeat (40) @(posedge clk);

        $display("=================================================");
        $display("Starting 7-Segment Controller Self-Checking Testbench");
        $display("=================================================");

        // Test 1: IDLE mode shows "2996" on Display 1 and "IdLE" on Display 0
        scan_all_digits();
        if (cap_seg1[7] !== CH_2 || cap_seg1[6] !== CH_9 || cap_seg1[5] !== CH_9 || cap_seg1[4] !== CH_6) begin
            $display("[FAIL] Display 1 playback_time 2996 mismatch!");
            failed_tests = failed_tests + 1;
        end else begin
            $display("[PASS] Display 1 shows 2996 accurately.");
        end
        if (cap_seg[3] !== CH_I || cap_seg[2] !== CH_d || cap_seg[1] !== CH_L || cap_seg[0] !== CH_E) begin
            $display("[FAIL] Display 0 IDLE text mismatch!");
            failed_tests = failed_tests + 1;
        end else begin
            $display("[PASS] Display 0 shows IdLE accurately.");
        end

        // Test 2: ALARM mode shows full 4-digit alarm_timestamp "2996" (no mod-100 truncation!)
        @(posedge clk);
        alarm_active    <= 1'b1;
        alarm_timestamp <= 16'd2996;
        repeat (40) @(posedge clk);

        scan_all_digits();
        if (cap_seg[3] !== CH_2 || cap_seg[2] !== CH_9 || cap_seg[1] !== CH_9 || cap_seg[0] !== CH_6) begin
            $display("[FAIL] Display 0 ALARM timestamp 2996 mismatch! got={%b,%b,%b,%b}",
                     cap_seg[3], cap_seg[2], cap_seg[1], cap_seg[0]);
            failed_tests = failed_tests + 1;
        end else begin
            $display("[PASS] Display 0 shows full 4-digit ALARM timestamp 2996 (no truncation)!");
        end

        // Test 3: Clamping at 9999 (10000 and 65535 must display "9999", not wrap mod 10000)
        // Plus rapid mid-conversion update must settle to final value 0000
        @(posedge clk);
        playback_time   <= 16'd10000;
        alarm_timestamp <= 16'd65535;
        repeat (60) @(posedge clk);
        scan_all_digits();
        if (cap_seg1[7] !== CH_9 || cap_seg1[6] !== CH_9 || cap_seg1[5] !== CH_9 || cap_seg1[4] !== CH_9 ||
            cap_seg[3]  !== CH_9 || cap_seg[2]  !== CH_9 || cap_seg[1]  !== CH_9 || cap_seg[0]  !== CH_9) begin
            $display("[FAIL] Clamping >= 10000 to 9999 failed!");
            failed_tests = failed_tests + 1;
        end else begin
            $display("[PASS] Values 10000 and 65535 clamp cleanly to 9999 (no wrap)!");
        end

        // Mid-conversion change to 0
        @(posedge clk);
        playback_time <= 16'd1234;
        repeat (5) @(posedge clk); // While bcd_busy is asserted
        playback_time <= 16'd0;
        repeat (60) @(posedge clk);
        scan_all_digits();
        if (cap_seg1[7] !== 7'b1000000 || cap_seg1[6] !== 7'b1000000 ||
            cap_seg1[5] !== 7'b1000000 || cap_seg1[4] !== 7'b1000000) begin
            $display("[FAIL] Mid-conversion update did not settle to 0000!");
            failed_tests = failed_tests + 1;
        end else begin
            $display("[PASS] Mid-conversion update settled cleanly to 0000!");
        end

        if (failed_tests == 0) begin
            $display("ALL TESTS PASSED! 7-Segment controller verified.");
        end else begin
            $display("FAILED with %0d errors!", failed_tests);
        end
        $display("=================================================");
        $finish;
    end

endmodule
