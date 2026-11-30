// Brendan Lynskey 2025
// axi_protocol_checker.sv -- reusable AXI4 handshake / burst checker (plain SystemVerilog,
// runs under Icarus 12, no SVA needed).  Passive: connect it to any AXI4 link.
//
// Checks (AXI4 A3.2.1 and A3.4):
//   1. VALID stable   : once VALID is high with READY low it stays high until the handshake.
//   2. payload stable : payload does not change while VALID is high and READY is low.
//   3. VALID !<- READY: VALID must not be derived from READY.  Heuristic: VALID changing in
//                       the same time step as READY, away from a clock edge, is a
//                       combinational READY->VALID path.
//   4. WLAST / RLAST  : LAST is high on, and only on, the (AxLEN+1)-th beat of each burst.
//                       W bursts are matched to AW in order (W may lead AW).  R bursts are
//                       matched to AR in order (use one checker per in-order target).
// Every violation prints a line starting "[AXI-CHK]" and bumps `errors`; run scripts
// fail on that tag.  One-line summary from `report()`.
`timescale 1ns/1ps

module axi_vr_chk #(
    parameter int W = 1,
    parameter NAME = "chan",
    parameter CH = "ch",
    parameter int IDX = 0
) (
    input logic clk,
    input logic rst,
    input logic valid,
    input logic ready,
    input logic [W-1:0] payload,
    output int errors
);
    logic pv = 0, pr = 0;
    logic [W-1:0] pp = '0;
    time t_edge = 0, t_ready = 0;
    initial errors = 0;

    always @(posedge clk) begin
        t_edge = $time;
        if (rst) begin
            pv <= 0; pr <= 0;
        end else begin
            if (pv && !pr && valid !== 1'b1) begin
                errors++;
                $display("[AXI-CHK] %s%0d %s VALID dropped before READY @%0t", NAME, IDX, CH, $time);
            end
            if (pv && !pr && valid === 1'b1 && payload !== pp) begin
                errors++;
                $display("[AXI-CHK] %s%0d %s payload changed while VALID&&!READY @%0t (%h -> %h)", NAME, IDX, CH, $time, pp, payload);
            end
            pv <= (valid === 1'b1); pr <= (ready === 1'b1); pp <= payload;
        end
    end

    // READY -> VALID combinational dependence (heuristic, see header): VALID moves in the
    // same time step as, and after, a READY change that is not a clock-edge update.
    // (READY depending on VALID is legal and is not flagged.)
    always @(ready) if (!rst) t_ready = $time;
    always @(valid) if (!rst) begin
        if (t_ready == $time && $time != t_edge) begin
            errors++;
            $display("[AXI-CHK] %s%0d %s VALID changed in the same step as READY (combinational READY->VALID) @%0t", NAME, IDX, CH, $time);
        end
    end
endmodule

module axi_protocol_checker #(
    parameter int AW_PW = 1,        // AW payload width (id, addr, len, size, burst ... concatenated)
    parameter int W_PW  = 1,        // W payload width (data, strb, last)
    parameter int B_PW  = 1,
    parameter int AR_PW = 1,
    parameter int R_PW  = 1,        // R payload width (id, data, resp, last)
    parameter bit CHECK_LAST = 1,
    parameter NAME = "axi",
    parameter int IDX = 0
) (
    input logic clk,
    input logic rst,
    input logic awvalid, input logic awready, input logic [AW_PW-1:0] awpayload, input logic [7:0] awlen,
    input logic wvalid,  input logic wready,  input logic [W_PW-1:0]  wpayload,  input logic wlast,
    input logic bvalid,  input logic bready,  input logic [B_PW-1:0]  bpayload,
    input logic arvalid, input logic arready, input logic [AR_PW-1:0] arpayload, input logic [7:0] arlen,
    input logic rvalid,  input logic rready,  input logic [R_PW-1:0]  rpayload,  input logic rlast
);
    int e_aw, e_w, e_b, e_ar, e_r;
    int errors;
    int aw_hs = 0, w_hs = 0, b_hs = 0, ar_hs = 0, r_hs = 0, w_bursts = 0, r_bursts = 0;

    axi_vr_chk #(.W(AW_PW), .NAME(NAME), .IDX(IDX), .CH("AW")) c_aw (clk, rst, awvalid, awready, awpayload, e_aw);
    axi_vr_chk #(.W(W_PW),  .NAME(NAME), .IDX(IDX), .CH("W"))  c_w  (clk, rst, wvalid,  wready,  wpayload,  e_w);
    axi_vr_chk #(.W(B_PW),  .NAME(NAME), .IDX(IDX), .CH("B"))  c_b  (clk, rst, bvalid,  bready,  bpayload,  e_b);
    axi_vr_chk #(.W(AR_PW), .NAME(NAME), .IDX(IDX), .CH("AR")) c_ar (clk, rst, arvalid, arready, arpayload, e_ar);
    axi_vr_chk #(.W(R_PW),  .NAME(NAME), .IDX(IDX), .CH("R"))  c_r  (clk, rst, rvalid,  rready,  rpayload,  e_r);

    int last_err = 0;
    assign errors = e_aw + e_w + e_b + e_ar + e_r + last_err;

    // ---- LAST checks ----
    int awq[$];            // AWLEN of accepted AW bursts not yet matched by W
    int wq[$];             // beats seen for completed W bursts not yet matched by AW
    int arq[$];
    int wbeat = 0, rbeat = 0;

    always @(posedge clk) begin
        if (rst) begin
            awq.delete(); wq.delete(); arq.delete(); wbeat = 0; rbeat = 0;
        end else begin
            if (awvalid === 1'b1 && awready === 1'b1) begin aw_hs++; awq.push_back(awlen); end
            if (arvalid === 1'b1 && arready === 1'b1) begin ar_hs++; arq.push_back(arlen); end
            if (bvalid === 1'b1 && bready === 1'b1) b_hs++;
            if (CHECK_LAST) begin
                if (wvalid === 1'b1 && wready === 1'b1) begin
                    w_hs++; wbeat++;
                    if (awq.size() > 0) begin
                        // expected last beat is awq[0]+1
                        if (wlast === 1'b1 && wbeat != awq[0] + 1) begin
                            last_err++;
                            $display("[AXI-CHK] %s%0d WLAST on beat %0d, AWLEN says %0d beats @%0t", NAME, IDX, wbeat, awq[0]+1, $time);
                        end else if (wlast !== 1'b1 && wbeat == awq[0] + 1) begin
                            last_err++;
                            $display("[AXI-CHK] %s%0d WLAST missing on final beat %0d @%0t", NAME, IDX, wbeat, $time);
                        end
                        if (wlast === 1'b1 || wbeat == awq[0] + 1) begin void'(awq.pop_front()); wbeat = 0; w_bursts++; end
                    end else if (wlast === 1'b1) begin
                        wq.push_back(wbeat); wbeat = 0;   // W ahead of AW: check when AW arrives
                    end
                end
                // W burst finished before its AW: compare once the AW is known
                if (wq.size() > 0 && awq.size() > 0) begin
                    if (wq[0] != awq[0] + 1) begin
                        last_err++;
                        $display("[AXI-CHK] %s%0d W burst of %0d beats but AWLEN says %0d @%0t", NAME, IDX, wq[0], awq[0]+1, $time);
                    end
                    void'(wq.pop_front()); void'(awq.pop_front()); w_bursts++;
                end
                if (rvalid === 1'b1 && rready === 1'b1) begin
                    r_hs++; rbeat++;
                    if (arq.size() > 0) begin
                        if (rlast === 1'b1 && rbeat != arq[0] + 1) begin
                            last_err++;
                            $display("[AXI-CHK] %s%0d RLAST on beat %0d, ARLEN says %0d beats @%0t", NAME, IDX, rbeat, arq[0]+1, $time);
                        end else if (rlast !== 1'b1 && rbeat == arq[0] + 1) begin
                            last_err++;
                            $display("[AXI-CHK] %s%0d RLAST missing on final beat %0d @%0t", NAME, IDX, rbeat, $time);
                        end
                        if (rlast === 1'b1 || rbeat == arq[0] + 1) begin void'(arq.pop_front()); rbeat = 0; r_bursts++; end
                    end else begin
                        last_err++;
                        $display("[AXI-CHK] %s%0d R beat with no outstanding AR @%0t", NAME, IDX, $time);
                    end
                end
            end
        end
    end

    task automatic report();
        $display("[AXI-CHK] %s%0d summary: errors=%0d  AW=%0d W=%0d(bursts %0d) B=%0d AR=%0d R=%0d(bursts %0d)",
                 NAME, IDX, errors, aw_hs, w_hs, w_bursts, b_hs, ar_hs, r_hs, r_bursts);
    endtask
endmodule
