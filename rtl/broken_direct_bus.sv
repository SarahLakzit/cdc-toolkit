// broken_direct_bus.sv — BROKEN multi-bit crossing (deliberately wrong).
//
// The mistake everyone makes once: just flop the whole bus into the
// destination domain and add a valid flag. Per bit this looks fine —
// but the bus changes many bits at once, each bit arrives at a slightly
// different time (the testbench skews them by 0/1 cycle, as routing
// does), and the receiver samples a TORN value: some bits from the old
// word, some from the new one. 7 -> 8 (0111 -> 1000) can be read as
// 15, 0, 3, ... anything.
//
// The valid flag does not save you: it is itself just one more bit
// crossing with the same skew, so it can go high while the data is
// mid-transition. Do not copy this module — it exists to be caught.
module broken_direct_bus #(
    parameter WIDTH = 8
) (
    input  wire             clk_dst,
    input  wire             rst_n,
    input  wire [WIDTH-1:0] data_async,  // already skewed per bit by TB
    input  wire             valid_async,
    output reg  [WIDTH-1:0] data_out,
    output reg              received
);
    always @(posedge clk_dst or negedge rst_n) begin
        if (!rst_n) begin
            data_out <= {WIDTH{1'b0}};
            received <= 1'b0;
        end else begin
            received <= 1'b0;
            if (valid_async) begin
                data_out <= data_async;  // torn when bits disagree in time
                received <= 1'b1;
            end
        end
    end
endmodule
