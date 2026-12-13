// tb_cdc.sv — one testbench for every CDC mode, portable across
// simulators (same rules as Project 14: no classes, no $urandom,
// embedded LFSR, one verdict line; runs on both open-source
// simulators). FSM style (no fork/join) for maximum tool portability.
//
//   +MODE=0  twoflop   correct single-bit synchronizer      -> PASS
//   +MODE=1  handshake correct multi-bit req/ack crossing   -> PASS
//   +MODE=2  direct    BROKEN multi-bit crossing            -> FAIL (bug caught)
//   +MODE=3  grayfifo  correct async FIFO (Gray pointers)   -> PASS
//   +MODE=4  binfifo   BROKEN async FIFO (binary pointers)  -> FAIL (bug caught)
//   +SEED=n  seeds the jitter/skew LFSR
//
// Race discipline: every cross-process signal is nonblocking, and every
// checked DUT output is sampled through one register stage, so the TB
// is immune to active-region ordering on any simulator.
//
// What the TB models honestly:
//   * two asynchronous clocks with per-cycle period jitter and a random
//     relative phase (what two real clock sources do)
//   * static per-bit arrival skew on every crossing bus (routing)
// What it does NOT model (see docs/): analog metastability voltages.
`timescale 1ns/1ps

module tb_cdc;
    localparam int NTRANS  = 400;      // transfers per run
    localparam int MAXIDLE = 40000;    // clk_b cycles without progress -> FAIL
    localparam int FBITS   = 3;        // FIFO DEPTH = 8

    integer mode = 0;
    integer seed = 1;
    initial begin
        if (!$value$plusargs("MODE=%d", mode)) mode = 0;
        if (!$value$plusargs("SEED=%d", seed)) seed = 1;
    end

    // ---------------- two jittered asynchronous clocks ---------------
    reg clk_a = 0, clk_b = 0, rst_n = 0;
    reg [31:0] lfsr_ca, lfsr_cb;
    always begin
        #7 clk_a = ~clk_a;   // writer slower -> FIFO runs near-empty,
        lfsr_ca = {lfsr_ca[30:0], lfsr_ca[31]^lfsr_ca[21]^lfsr_ca[1]^lfsr_ca[0]};
        if (lfsr_ca[7]) #1;  // which is where torn-pointer bugs live
    end
    always begin
        #5 clk_b = ~clk_b;
        lfsr_cb = {lfsr_cb[30:0], lfsr_cb[31]^lfsr_cb[21]^lfsr_cb[1]^lfsr_cb[0]};
        if (lfsr_cb[5]) #1;
    end

    reg [31:0] lfsr_sk;
    integer errors = 0;
    integer received_count = 0;
    integer expected = 1;
    integer sent = 1;
    reg done = 0;

    // ================= MODE 0: twoflop =================
    reg  lvl_a = 0;
    wire lvl_b;
    twoflop_sync u_lvl (.clk_dst(clk_b), .rst_n(rst_n),
                        .d_async(lvl_a), .q_sync(lvl_b));
    reg [31:0] lfsr0;
    integer    toggle_cnt = 0;
    reg [2:0]  gap = 0;
    // driver (clk_a domain)
    always @(posedge clk_a or negedge rst_n) begin
        if (!rst_n) begin
            lvl_a <= 0; toggle_cnt <= 0; gap <= 0;
            lfsr0 <= 32'h12345678;
        end else if (mode == 0 && toggle_cnt < 200) begin
            lfsr0 <= {lfsr0[30:0], lfsr0[31]^lfsr0[21]^lfsr0[1]^lfsr0[0]};
            if (gap == 0) begin
                lvl_a <= lfsr0[9];
                gap   <= 1 + lfsr0[6:4];        // hold 2..8 clk_a cycles
                toggle_cnt <= toggle_cnt + 1;
            end else gap <= gap - 1;
        end else if (mode == 0 && toggle_cnt >= 200) done <= 1;
    end
    // checker (clk_b domain): after 6 stable dst cycles, output must
    // have followed the input
    reg [7:0] stable_cnt = 0;
    reg       lvl_a_q = 0;
    always @(posedge clk_b) begin
        if (rst_n && mode == 0) begin
            lvl_a_q <= lvl_a;
            if (lvl_a == lvl_a_q) begin
                // input still settled; only now may we demand that the
                // 2-flop output has caught up
                if (stable_cnt < 255) stable_cnt <= stable_cnt + 1;
                if (stable_cnt >= 6 && lvl_b !== lvl_a) begin
                    errors <= errors + 1;
                    $display("SYNC-LAG: input stable %0d dst cycles, output=%b expected=%b",
                             stable_cnt, lvl_b, lvl_a);
                end
            end else stable_cnt <= 0;
        end
    end

    // ================= MODE 1: handshake ================
    reg         hs_send = 0;
    reg  [7:0]  hs_data = 0;
    wire        hs_busy;
    wire [7:0]  hs_out;
    wire        hs_recv;
    req_ack_sync #(.WIDTH(8)) u_hs (
        .clk_src(clk_a), .rst_n(rst_n), .send(hs_send),
        .data_in(hs_data), .busy(hs_busy),
        .clk_dst(clk_b), .data_out(hs_out), .received(hs_recv)
    );
    // producer
    always @(posedge clk_a or negedge rst_n) begin
        if (!rst_n) begin hs_send <= 0; hs_data <= 0; end
        else if (mode == 1) begin
            hs_send <= 0;
            if (sent <= NTRANS && !hs_busy && !hs_send) begin
                hs_data <= sent[7:0];
                hs_send <= 1;
                sent    <= sent + 1;
            end
        end
    end
    // consumer (registered sampling -> race-free)
    reg       hs_recv_q = 0;
    reg [7:0] hs_out_q  = 0;
    always @(posedge clk_b) begin
        if (rst_n && mode == 1) begin
            hs_recv_q <= hs_recv;
            hs_out_q  <= hs_out;
            if (hs_recv_q) begin
                received_count <= received_count + 1;
                if (hs_out_q !== expected[7:0]) begin
                    errors <= errors + 1;
                    if (errors <= 5)
                        $display("MISMATCH exp=%0d got=%0d", expected, hs_out_q);
                end
                expected <= expected + 1;
            end
        end
    end

    // ================= MODE 2: direct (BROKEN) ==========
    reg  [7:0] dc_data = 0, dc_data_d = 0;
    reg        dc_valid = 0;
    reg  [7:0] dc_skew_sel = 0;            // static per-bit routing skew
    wire [7:0] dc_bus_skewed;
    genvar gb;
    generate
        for (gb = 0; gb < 8; gb = gb + 1) begin : dcbits
            assign dc_bus_skewed[gb] = dc_skew_sel[gb] ? dc_data_d[gb]
                                                        : dc_data[gb];
        end
    endgenerate
    wire [7:0] dc_out;
    wire       dc_recv;
    broken_direct_bus #(.WIDTH(8)) u_dc (
        .clk_dst(clk_b), .rst_n(rst_n),
        .data_async(dc_bus_skewed), .valid_async(dc_valid),
        .data_out(dc_out), .received(dc_recv)
    );
    // producer: back-to-back words, worst case for tearing
    always @(posedge clk_a or negedge rst_n) begin
        if (!rst_n) begin dc_data <= 0; dc_data_d <= 0; dc_valid <= 0; end
        else if (mode == 2) begin
            dc_data_d <= dc_data;
            if (sent <= NTRANS) begin
                dc_valid <= 1;
                dc_data  <= sent[7:0];
                sent     <= sent + 1;
            end else dc_valid <= 0;
        end
    end
    // consumer: every received word must equal the running expectation
    reg       dc_recv_q = 0;
    reg [7:0] dc_out_q  = 0;
    always @(posedge clk_b) begin
        if (rst_n && mode == 2) begin
            dc_recv_q <= dc_recv;
            dc_out_q  <= dc_out;
            if (dc_recv_q) begin
                received_count <= received_count + 1;
                if (dc_out_q !== expected[7:0]) begin
                    errors <= errors + 1;
                    if (errors <= 5)
                        $display("TORN exp=%0d got=%0d", expected, dc_out_q);
                    expected <= dc_out_q + 1;   // resync, keep counting
                end else
                    expected <= expected + 1;
            end
        end
    end

    // ================= MODE 3/4: FIFOs ==================
    wire        wr_en, rd_en;
    reg  [15:0] wr_data = 1;
    wire [15:0] rd_data_g, rd_data_b;
    wire        full_g, empty_g, full_b, empty_b;
    reg  [FBITS:0] wptr_skew = 0, rptr_skew = 0;

    gray_async_fifo #(.WIDTH(16), .DEPTH(8), .ABITS(FBITS)) u_gf (
        .clk_wr(clk_a), .clk_rd(clk_b), .rst_n(rst_n),
        .wr_en(wr_en), .wr_data(wr_data), .full(full_g),
        .rd_en(rd_en), .rd_data(rd_data_g), .empty(empty_g),
        .wptr_skew(wptr_skew), .rptr_skew(rptr_skew)
    );
    broken_binary_fifo #(.WIDTH(16), .DEPTH(8), .ABITS(FBITS)) u_bf (
        .clk_wr(clk_a), .clk_rd(clk_b), .rst_n(rst_n),
        .wr_en(wr_en), .wr_data(wr_data), .full(full_b),
        .rd_en(rd_en), .rd_data(rd_data_b), .empty(empty_b),
        .wptr_skew(wptr_skew), .rptr_skew({(FBITS+1){1'b0}}) // read-side
    );                                          // write-pointer crossing
                                                // is enough to break it;
                                                // see docs

    wire       full_s  = (mode == 3) ? full_g  : full_b;
    wire       empty_s = (mode == 3) ? empty_g : empty_b;
    wire [15:0] rd_s   = (mode == 3) ? rd_data_g : rd_data_b;

    // producer/consumer use COMBINATIONAL request wires: at every
    // clock edge the TB and the DUT sample the identical settled value
    // of (wr_en, full) / (rd_en, empty), so every acceptance the TB
    // counts is exactly the transfer the DUT performs. No lag, no
    // phantom writes, no phantom reads.
    integer words_left = 0;
    assign wr_en = rst_n && (mode >= 3) && (words_left > 0) && !full_s;
    always @(posedge clk_a or negedge rst_n) begin
        if (!rst_n) begin wr_data <= 1; words_left <= NTRANS; end
        else if (mode >= 3 && wr_en) begin   // DUT accepts this word now
            words_left <= words_left - 1;
            wr_data    <= wr_data + 1;
        end
    end
    assign rd_en = rst_n && (mode >= 3) && !empty_s;
    integer drain = 0;
    always @(posedge clk_b) begin
        if (rst_n && mode >= 3 && rd_en) begin
            // DUT reads mem[rbin] at this same edge; rd_s is still the
            // pre-edge word, which is the word being consumed
            if (received_count < NTRANS) begin
                if (rd_s !== expected[15:0]) begin
                    errors <= errors + 1;
                    if (errors <= 5)
                        $display("LOSS/DUP exp=%0d got=%0d", expected, rd_s);
                    expected <= rd_s + 1;   // resync, keep counting
                end else
                    expected <= expected + 1;
            end else begin
                // every read after the last real word is an underflow
                // phantom: the FIFO handed out data it did not have
                errors <= errors + 1;
                if (errors <= 12)
                    $display("PHANTOM read #%0d: FIFO underflow, stale=%0d",
                             received_count + 1, rd_s);
            end
            received_count <= received_count + 1;
        end
        // drain window: after the last real word, keep watching for
        // phantom reads before declaring the result
        if (rst_n && mode >= 3 && received_count >= NTRANS)
            drain <= drain + 1;
    end

    // arrival-time jitter: per-bit skew on the crossing pointers is
    // re-drawn periodically (models clock jitter moving bits across
    // the sampling edge — the physical origin of torn multi-bit words)
    integer skew_timer = 0;
    always @(posedge clk_a) begin
        if (rst_n && mode >= 3) begin
            lfsr_sk <= {lfsr_sk[30:0], lfsr_sk[31]^lfsr_sk[21]^lfsr_sk[1]^lfsr_sk[0]};
            if (skew_timer == 12) begin
                skew_timer <= 0;
                wptr_skew <= lfsr_sk[FBITS:0];
                rptr_skew <= lfsr_sk[FBITS+8:8];
            end else skew_timer <= skew_timer + 1;
        end
    end

    // ---------------- init / watchdog / verdict ----------------------
    integer idle = 0;
    integer last_recv = -1;
    initial begin
        lfsr_ca = (seed * 32'h9E3779B1) | 32'h1;
        lfsr_cb = (seed * 32'h85EBCA6B) | 32'h1;
        lfsr_sk   = (seed * 32'h27D4EB2D) | 32'h1;
        dc_skew_sel = (seed * 7) & 8'hFF;
        wptr_skew   = (seed * 3) & 5'h1F;
        rptr_skew   = (seed * 5) & 5'h1F;
        #(seed % 7);
        repeat (4) @(posedge clk_a);
        rst_n = 1;
    end

    always @(posedge clk_b) begin
        if (!rst_n) begin idle <= 0; end
        else begin
            if (received_count != last_recv) begin
                idle      <= 0;
                last_recv <= received_count;
            end else idle <= idle + 1;

            if (mode == 0) begin
                if (done) begin
                    repeat (8) @(posedge clk_b);
                    if (errors == 0)
                        $display("CDC_RESULT: PASS mode=%0d seed=%0d toggles=%0d",
                                 mode, seed, toggle_cnt);
                    else
                        $display("CDC_RESULT: FAIL mode=%0d seed=%0d errors=%0d",
                                 mode, seed, errors);
                    $finish;
                end
            end else if (mode >= 3) begin
                if (drain > 300) begin
                    if (errors == 0)
                        $display("CDC_RESULT: PASS mode=%0d seed=%0d transfers=%0d",
                                 mode, seed, received_count);
                    else
                        $display("CDC_RESULT: FAIL mode=%0d seed=%0d errors=%0d",
                                 mode, seed, errors);
                    $finish;
                end
            end else begin
                if (received_count >= NTRANS) begin
                    if (errors == 0)
                        $display("CDC_RESULT: PASS mode=%0d seed=%0d transfers=%0d",
                                 mode, seed, received_count);
                    else
                        $display("CDC_RESULT: FAIL mode=%0d seed=%0d errors=%0d",
                                 mode, seed, errors);
                    $finish;
                end
                if (idle > MAXIDLE) begin
                    $display("TIMEOUT: deadlock after %0d transfers",
                             received_count);
                    $display("CDC_RESULT: FAIL mode=%0d seed=%0d errors=%0d",
                             mode, seed, errors + (NTRANS - received_count));
                    $finish;
                end
            end
        end
    end

    // global backstop
    initial begin
        #(MAXIDLE * 24 * 20);
        $display("CDC_RESULT: FAIL mode=%0d seed=%0d errors=%0d (global timeout)",
                 mode, seed, errors + 1);
        $finish;
    end
endmodule
