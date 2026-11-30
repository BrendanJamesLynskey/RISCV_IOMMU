// axi_chan_mon.sv -- AXI4 handshake-stability monitor for one channel.
// Flags (a) VALID dropped before READY, (b) payload changed while VALID && !READY,
// (c) VALID re-asserted the cycle after a handshake with an unchanged payload
// (a duplicate beat) when allow_b2b=0.
module axi_chan_mon #(parameter int W = 32, parameter string NAME = "chan", parameter bit ALLOW_B2B = 0)
(
    input logic clk, input logic rst, input logic valid, input logic ready, input logic [W-1:0] payload
);
    logic pv = 0, pr = 0; logic [W-1:0] pp = '0;
    int drops = 0, changes = 0, dups = 0;
    always @(posedge clk) begin
        if (rst) begin pv <= 0; pr <= 0; end
        else begin
            if (pv && !pr && !valid) begin drops++; $display("[MON] %s VALID dropped before READY @%0t", NAME, $time); end
            if (pv && !pr && valid && payload !== pp) begin changes++;
                $display("[MON] %s payload changed while VALID&&!READY @%0t (%h -> %h)", NAME, $time, pp, payload); end
            if (!ALLOW_B2B && pv && pr && valid && payload === pp) begin dups++;
                $display("[MON] %s duplicate beat after handshake @%0t payload %h", NAME, $time, payload); end
            pv <= valid; pr <= ready; pp <= payload;
        end
    end
endmodule
