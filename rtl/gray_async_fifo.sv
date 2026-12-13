// gray_async_fifo.sv — CORRECT asynchronous FIFO (Cummings style).
//
// Why Gray code: the write pointer must cross into the read clock
// domain (and vice versa). A binary pointer changes several bits at
// once (7 -> 8 is 0111 -> 1000, four bits); if the receiving domain
// samples mid-transition, each bit can land on a different side of the
// edge and the pointer reads as garbage -> false full/empty -> data
// loss or duplication (see broken_binary_fifo.sv).
//
// A Gray-coded pointer changes EXACTLY ONE bit per increment, so even
// a sample taken during the transition reads either the old or the new
// pointer — both are valid, and the FIFO stays correct (at worst it
// looks one entry emptier/fuller for one cycle).
//
// The per-bit `*_skew` inputs let the TESTBENCH model the physical
// reality that each bit of a bus arrives at a slightly different time
// (clock skew + routing). Correct Gray design is immune to this.
module gray_async_fifo #(
    parameter WIDTH = 8,
    parameter DEPTH = 8,          // must be a power of two
    parameter ABITS = 3           // log2(DEPTH)
) (
    input  wire             clk_wr,
    input  wire             clk_rd,
    input  wire             rst_n,
    // write domain
    input  wire             wr_en,
    input  wire [WIDTH-1:0] wr_data,
    output wire             full,
    // read domain
    input  wire             rd_en,
    output wire [WIDTH-1:0] rd_data,
    output wire             empty,
    // testbench-injected per-bit arrival skew for the crossing pointers.
    // Each bit selects between the current and the previous-cycle value
    // of that pointer bit. Tie to 0 in a perfect world.
    input  wire [ABITS:0]   wptr_skew,
    input  wire [ABITS:0]   rptr_skew
);
    // ---------------- memory ----------------
    reg [WIDTH-1:0] mem [0:DEPTH-1];

    // ---------------- pointers (binary + gray), ABITS+1 wide to
    // distinguish full from empty ----------------
    reg [ABITS:0] wbin, rbin;
    reg [ABITS:0] wgray, rgray;

    // skewed sampling: per bit, current or 1-cycle-old value
    reg  [ABITS:0] wgray_wr_d, rgray_rd_d;
    wire [ABITS:0] wgray_sk = (wgray_skew_sel(wgray, wgray_wr_d, wptr_skew));
    wire [ABITS:0] rgray_sk = (wgray_skew_sel(rgray, rgray_rd_d, rptr_skew));

    function [ABITS:0] wgray_skew_sel;
        input [ABITS:0] cur, prev, sel;
        integer i;
        begin
            for (i = 0; i <= ABITS; i = i + 1)
                wgray_skew_sel[i] = sel[i] ? prev[i] : cur[i];
        end
    endfunction

    // delay lines used by the skew model
    always @(posedge clk_wr or negedge rst_n)
        if (!rst_n) wgray_wr_d <= 0; else wgray_wr_d <= wgray;
    always @(posedge clk_rd or negedge rst_n)
        if (!rst_n) rgray_rd_d <= 0; else rgray_rd_d <= rgray;

    // ---------------- pointer sync (2-flop, per direction) -----------
    // read pointer -> write domain   (with skewed arrival)
    reg [ABITS:0] rq1, rq2;
    always @(posedge clk_wr or negedge rst_n)
        if (!rst_n) begin rq1 <= 0; rq2 <= 0; end
        else        begin rq1 <= rgray_sk; rq2 <= rq1; end

    // write pointer -> read domain   (with skewed arrival)
    reg [ABITS:0] wq1, wq2;
    always @(posedge clk_rd or negedge rst_n)
        if (!rst_n) begin wq1 <= 0; wq2 <= 0; end
        else        begin wq1 <= wgray_sk; wq2 <= wq1; end

    // ---------------- write side ----------------
    // NOTE: full is REGISTERED (Cummings style). A combinational
    // full = f(wbin_next) with wbin_next = f(full) would be a
    // combinational loop.
    reg wfull_r;
    wire [ABITS:0] wbin_next  = wbin + ((wr_en && !wfull_r) ? 1'b1 : 1'b0);
    wire [ABITS:0] wgray_next = (wbin_next >> 1) ^ wbin_next;
    always @(posedge clk_wr or negedge rst_n) begin
        if (!rst_n) begin
            wbin <= 0; wgray <= 0;
        end else if (wr_en && !wfull_r) begin
            mem[wbin[ABITS-1:0]] <= wr_data;
            wbin  <= wbin_next;
            wgray <= wgray_next;
        end
    end

    // gray -> binary of the synced read pointer
    wire [ABITS:0] rq2_bin;
    assign rq2_bin[ABITS] = rq2[ABITS];
    genvar gi;
    generate
        for (gi = ABITS-1; gi >= 0; gi = gi - 1) begin : g2b_w
            assign rq2_bin[gi] = rq2_bin[gi+1] ^ rq2[gi];
        end
    endgenerate
    // full when the next write pointer equals the synced read pointer
    // with the two MSBs inverted (wrap-around rule) — registered
    always @(posedge clk_wr or negedge rst_n)
        if (!rst_n) wfull_r <= 1'b0;
        else wfull_r <= (wgray_next == {~rq2[ABITS:ABITS-1], rq2[ABITS-2:0]});
    assign full = wfull_r;

    // ---------------- read side ----------------
    reg rempty_r;
    wire [ABITS:0] rbin_next  = rbin + ((rd_en && !rempty_r) ? 1'b1 : 1'b0);
    wire [ABITS:0] rgray_next = (rbin_next >> 1) ^ rbin_next;
    always @(posedge clk_rd or negedge rst_n) begin
        if (!rst_n) begin
            rbin <= 0; rgray <= 0;
        end else if (rd_en && !rempty_r) begin
            rbin  <= rbin_next;
            rgray <= rgray_next;
        end
    end
    assign rd_data = mem[rbin[ABITS-1:0]];

    wire [ABITS:0] wq2_bin;
    assign wq2_bin[ABITS] = wq2[ABITS];
    generate
        for (gi = ABITS-1; gi >= 0; gi = gi - 1) begin : g2b_r
            assign wq2_bin[gi] = wq2_bin[gi+1] ^ wq2[gi];
        end
    endgenerate
    always @(posedge clk_rd or negedge rst_n)
        if (!rst_n) rempty_r <= 1'b1;
        else rempty_r <= (rgray_next == wq2);
    assign empty = rempty_r;

    // silence unused warnings for the decoded binaries (kept for debug)
    wire unused = &{1'b0, rq2_bin, wq2_bin};
endmodule
