// twoflop_sync.sv — CORRECT single-bit clock-domain crossing.
//
// The industry-standard 2-flop synchronizer: the first flop may go
// metastable, but it has almost a full clock period to resolve before
// the second flop samples it. Mean time between failures grows
// exponentially with the extra settling time.
//
// Use for: single-bit LEVELS and slowly-changing control signals.
// NOT for: multi-bit buses (each bit can resolve differently -> torn
// values; see broken_direct_bus.sv) and NOT for narrow pulses (they can
// be missed entirely; use req_ack_sync.sv).
module twoflop_sync (
    input  wire clk_dst,
    input  wire rst_n,
    input  wire d_async,
    output wire q_sync
);
    reg stage1, stage2;
    always @(posedge clk_dst or negedge rst_n) begin
        if (!rst_n) begin
            stage1 <= 1'b0;
            stage2 <= 1'b0;
        end else begin
            stage1 <= d_async;
            stage2 <= stage1;
        end
    end
    assign q_sync = stage2;
endmodule
