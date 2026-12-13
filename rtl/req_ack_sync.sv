// req_ack_sync.sv — CORRECT multi-bit bus crossing (4-phase handshake).
//
// You cannot synchronize a multi-bit bus bit-by-bit: each bit can
// resolve on a different side of the clock edge, tearing the value
// (see broken_direct_bus.sv). The safe pattern is a handshake:
//
//   1. Sender puts DATA on the bus and HOLDS it stable.
//   2. Sender raises REQ (single bit, safe to 2-flop sync).
//   3. Receiver sees synced REQ, samples the now-long-stable bus.
//   4. Receiver raises ACK (single bit back, synced). Sender sees it,
//      drops REQ; receiver drops ACK. Only then may DATA change.
//
// Cost: several cycles per transfer. That is the price of safety.
module req_ack_sync #(
    parameter WIDTH = 8
) (
    // sender domain
    input  wire             clk_src,
    input  wire             rst_n,
    input  wire             send,        // pulse: start one transfer
    input  wire [WIDTH-1:0] data_in,
    output reg              busy,
    // receiver domain
    input  wire             clk_dst,
    output reg  [WIDTH-1:0] data_out,
    output reg              received     // 1 dst-cycle pulse per transfer
);
    // ---- sender ----
    // Full 4-phase FSM. The naive version (req=0 the moment ack arrives,
    // busy cleared immediately) has a race: a new transfer can raise req
    // again before the receiver ever SAW req low, so the receiver misses
    // the transfer entirely. State 2 waits for ack to fall first.
    reg [WIDTH-1:0] data_hold;
    reg             req;
    reg [1:0]       state;
    wire            ack_sync;

    localparam S_IDLE    = 2'd0;
    localparam S_WAIT_HI = 2'd1;   // req=1, waiting for ack=1
    localparam S_WAIT_LO = 2'd2;   // req=0, waiting for ack=0

    always @(posedge clk_src or negedge rst_n) begin
        if (!rst_n) begin
            req       <= 1'b0;
            busy      <= 1'b0;
            state     <= S_IDLE;
            data_hold <= {WIDTH{1'b0}};
        end else begin
            case (state)
                S_IDLE: begin
                    if (send && !busy) begin
                        data_hold <= data_in;
                        req       <= 1'b1;
                        busy      <= 1'b1;
                        state     <= S_WAIT_HI;
                    end
                end
                S_WAIT_HI: begin
                    if (ack_sync) begin
                        req   <= 1'b0;   // receiver got it; drop req
                        state <= S_WAIT_LO;
                    end
                end
                S_WAIT_LO: begin
                    if (!ack_sync) begin // receiver saw req low; cycle done
                        busy  <= 1'b0;
                        state <= S_IDLE;
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end

    // ---- req: source -> destination (single bit, 2-flop) ----
    wire req_sync;
    twoflop_sync u_req_sync (.clk_dst(clk_dst), .rst_n(rst_n),
                             .d_async(req), .q_sync(req_sync));

    // ---- receiver ----
    reg ack;
    reg req_seen;
    always @(posedge clk_dst or negedge rst_n) begin
        if (!rst_n) begin
            ack       <= 1'b0;
            req_seen  <= 1'b0;
            received  <= 1'b0;
            data_out  <= {WIDTH{1'b0}};
        end else begin
            received <= 1'b0;
            if (req_sync && !req_seen) begin
                data_out <= data_hold;  // bus has been stable for cycles
                received <= 1'b1;
                ack      <= 1'b1;
                req_seen <= 1'b1;
            end else if (!req_sync && req_seen) begin
                ack      <= 1'b0;       // complete the 4-phase
                req_seen <= 1'b0;
            end
        end
    end

    // ---- ack: destination -> source (single bit, 2-flop) ----
    twoflop_sync u_ack_sync (.clk_dst(clk_src), .rst_n(rst_n),
                             .d_async(ack), .q_sync(ack_sync));
endmodule
