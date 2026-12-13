// broken_binary_fifo.sv — BROKEN asynchronous FIFO (deliberately wrong).
//
// Identical structure to gray_async_fifo, but the pointers cross the
// clock domains in BINARY. A binary pointer changes several bits at
// once (7 -> 8 flips four bits). The testbench skews each bit's arrival
// by 0 or 1 cycle — exactly what routing and clock skew do in silicon —
// and the receiving domain then samples a TORN pointer (some bits old,
// some new). A torn pointer produces false full/empty flags, which
// cause lost or duplicated data. The testbench detects it.
//
// This is the classic "it passed my simple test but corrupts data on
// the real chip" bug. Do not copy this module — it exists to be caught.
module broken_binary_fifo #(
    parameter WIDTH = 8,
    parameter DEPTH = 8,
    parameter ABITS = 3
) (
    input  wire             clk_wr,
    input  wire             clk_rd,
    input  wire             rst_n,
    input  wire             wr_en,
    input  wire [WIDTH-1:0] wr_data,
    output wire             full,
    input  wire             rd_en,
    output wire [WIDTH-1:0] rd_data,
    output wire             empty,
    input  wire [ABITS:0]   wptr_skew,
    input  wire [ABITS:0]   rptr_skew
);
    reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [ABITS:0] wbin, rbin;

    reg  [ABITS:0] wbin_d, rbin_d;
    wire [ABITS:0] wbin_sk = skew_sel(wbin, wbin_d, wptr_skew);
    wire [ABITS:0] rbin_sk = skew_sel(rbin, rbin_d, rptr_skew);

    function [ABITS:0] skew_sel;
        input [ABITS:0] cur, prev, sel;
        integer i;
        begin
            for (i = 0; i <= ABITS; i = i + 1)
                skew_sel[i] = sel[i] ? prev[i] : cur[i];
        end
    endfunction

    always @(posedge clk_wr or negedge rst_n)
        if (!rst_n) wbin_d <= 0; else wbin_d <= wbin;
    always @(posedge clk_rd or negedge rst_n)
        if (!rst_n) rbin_d <= 0; else rbin_d <= rbin;

    // WRONG: binary pointers crossing domains through plain 2-flop
    // chains. 2-flop protects single bits from metastability; it does
    // NOTHING for multi-bit coherency.
    reg [ABITS:0] rq1, rq2;
    always @(posedge clk_wr or negedge rst_n)
        if (!rst_n) begin rq1 <= 0; rq2 <= 0; end
        else        begin rq1 <= rbin_sk; rq2 <= rq1; end

    reg [ABITS:0] wq1, wq2;
    always @(posedge clk_rd or negedge rst_n)
        if (!rst_n) begin wq1 <= 0; wq2 <= 0; end
        else        begin wq1 <= wbin_sk; wq2 <= wq1; end

    reg wfull_r, rempty_r;
    wire [ABITS:0] wbin_next = wbin + ((wr_en && !wfull_r) ? 1'b1 : 1'b0);
    always @(posedge clk_wr or negedge rst_n) begin
        if (!rst_n) wbin <= 0;
        else if (wr_en && !wfull_r) begin
            mem[wbin[ABITS-1:0]] <= wr_data;
            wbin <= wbin_next;
        end
    end

    wire [ABITS:0] rbin_next = rbin + ((rd_en && !rempty_r) ? 1'b1 : 1'b0);
    always @(posedge clk_rd or negedge rst_n) begin
        if (!rst_n) rbin <= 0;
        else if (rd_en && !rempty_r) rbin <= rbin_next;
    end
    assign rd_data = mem[rbin[ABITS-1:0]];

    // binary full/empty on the torn pointers — the source of the bug
    always @(posedge clk_wr or negedge rst_n)
        if (!rst_n) wfull_r <= 1'b0;
        else wfull_r <= (wbin_next[ABITS]     != rq2[ABITS]) &&
                        (wbin_next[ABITS-1:0] == rq2[ABITS-1:0]);
    always @(posedge clk_rd or negedge rst_n)
        if (!rst_n) rempty_r <= 1'b1;
        else rempty_r <= (rbin_next == wq2);
    assign full  = wfull_r;
    assign empty = rempty_r;
endmodule
