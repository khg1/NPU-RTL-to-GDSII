//=============================================================================
// dma_engine  (clk domain)
//
// 1. Drains the command FIFO: SRAM-window commands are written through SRAM
//    port 0, CSR commands update CFG / SCALE / BASE, and CTRL.start launches
//    a job.
// 2. A job reads TOTAL_BEATS words from SRAM port 1 starting at BASE and
//    streams their low BEAT_WIDTH bits into npu_core as back-to-back beats.
// 3. When npu_core pulses out_valid, done_toggle flips (crosses to aclk).
//
// The FIFO is not drained while a job runs, so CFG / SCALE stay stable for
// the whole npu_core transaction, as npu_core requires.
//
// job_active is the clock-gate enable for npu_core: high from the edge that
// enters D_WAIT until the edge that leaves D_RESULT. That covers the first
// beat (>= 3 cycles after D_WAIT) and the edge after out_valid, which
// returns npu_core to IDLE before its clock stops.
//=============================================================================
module dma_engine
	import dma_pkg::*;
#(
	parameter int ACC_WIDTH = 32,
	parameter int BEAT_WIDTH = 16,		// npu_core data_in width
	parameter int TOTAL_BEATS = 5		// beats per job, must match npu_core
)(
	input	logic					clk, resetn,

	// command FIFO, read side
	output	logic					cmd_rd_en,
	input	dma_cmd_t				cmd_rdata,	// valid the cycle after cmd_rd_en
	input	logic					cmd_rempty,

	// SRAM: port 0 writes, port 1 reads, both clocked by clk
	output	logic					sram_csb0, sram_web0,
	output	logic	[3:0]				sram_wmask0,
	output	logic	[SRAM_AW-1:0]			sram_addr0,
	output	logic	[31:0]				sram_din0,
	output	logic					sram_csb1,
	output	logic	[SRAM_AW-1:0]			sram_addr1,
	input	logic	[31:0]				sram_dout1,

	// npu_core
	output	logic	signed	[BEAT_WIDTH-1:0]	npu_data_in,
	output	logic					npu_valid,
	input	logic					npu_ready,
	input	logic					npu_out_valid,
	output	logic	[1:0]				npu_vec_op_sel, npu_act_fn_sel,
	output	logic	signed	[ACC_WIDTH-1:0]		npu_vect_scale,
	output	logic					job_active,	// npu_core clock-gate enable

	// to the aclk domain
	output	logic					done_toggle
);

typedef	enum	logic [1:0]	{D_IDLE = 2'h0, D_WAIT = 2'h1, D_STREAM = 2'h2, D_RESULT = 2'h3} state_t;

state_t current_state, next_state;

logic					cmd_valid;	// cmd_rdata holds a popped command
logic					cmd_start;
logic	[SRAM_AW-1:0]			base_q;
logic	[$clog2(TOTAL_BEATS):0]		beat_cnt;
logic					rd_issued, beat_valid;
logic	[BEAT_WIDTH-1:0]		beat_data;

//===================== command FIFO =====================
// The FIFO read is registered, so a popped command is decoded one cycle
// later. Popping also stops in the cycle START is decoded, so nothing queued
// behind START (e.g. the next job's CFG) is consumed before this job runs.
assign cmd_start = cmd_valid && cmd_rdata.is_csr && (cmd_rdata.addr == SRAM_AW'(CSR_CTRL)) && cmd_rdata.data[0];
assign cmd_rd_en = !cmd_rempty && (current_state == D_IDLE) && !cmd_start;

always_ff @(posedge clk or negedge resetn) begin
	if(!resetn)	cmd_valid <= 0;
	else		cmd_valid <= cmd_rd_en;
end

assign sram_csb0	= !(cmd_valid && !cmd_rdata.is_csr);
assign sram_web0	= 1'b0;		// port 0 is only used for writes
assign sram_wmask0	= cmd_rdata.strb;
assign sram_addr0	= cmd_rdata.addr;
assign sram_din0	= cmd_rdata.data;

always_ff @(posedge clk or negedge resetn) begin
	if(!resetn) begin
		npu_vec_op_sel	<= '0;
		npu_act_fn_sel	<= '0;
		npu_vect_scale	<= '0;
		base_q		<= '0;
	end
	else if(cmd_valid && cmd_rdata.is_csr) begin
		case (cmd_rdata.addr[4:0])
			CSR_CFG: begin
				npu_vec_op_sel	<= cmd_rdata.data[1:0];
				npu_act_fn_sel	<= cmd_rdata.data[3:2];
			end
			CSR_SCALE:	npu_vect_scale	<= ACC_WIDTH'(signed'(cmd_rdata.data));
			CSR_BASE:	base_q		<= cmd_rdata.data[SRAM_AW-1:0];
			default:	;
		endcase
	end
end

//===================== SRAM -> npu_core streaming =====================
assign sram_csb1	= (current_state != D_STREAM);
assign sram_addr1	= base_q + SRAM_AW'(beat_cnt);

always_ff @(posedge clk or negedge resetn) begin
	if(!resetn)				beat_cnt <= '0;
	else if(current_state == D_STREAM)	beat_cnt <= beat_cnt + 1;
	else					beat_cnt <= '0;
end

// The macro drives dout1 off the falling edge after the address edge (its
// .lib times dout from the falling edge of clk1), so the word is sampled one
// cycle after the read is issued. beat_data re-registers it so npu_core sees
// a flop-to-flop path instead of the macro's half-cycle output path.
always_ff @(posedge clk or negedge resetn) begin
	if(!resetn) begin
		rd_issued	<= 0;
		beat_valid	<= 0;
	end
	else begin
		rd_issued	<= (current_state == D_STREAM);
		beat_valid	<= rd_issued;
	end
end

always_ff @(posedge clk) begin
	if(rd_issued)	beat_data <= sram_dout1[BEAT_WIDTH-1:0];
end

assign npu_valid	= beat_valid;
assign npu_data_in	= beat_data;

//===================== job done =====================
always_ff @(posedge clk or negedge resetn) begin
	if(!resetn)						done_toggle <= 0;
	else if((current_state == D_RESULT) && npu_out_valid)	done_toggle <= ~done_toggle;
end

//===================== FSM =====================
// job_active is its own flop (equal to current_state != D_IDLE) so the
// clock-gate enable path starts at a register with no decode logic: the ICG
// sits near the clock root, so its gating check is tighter than a normal
// flop-to-flop setup.
always_ff @(posedge clk or negedge resetn) begin
	if(!resetn) begin
		current_state	<= D_IDLE;
		job_active	<= 0;
	end
	else begin
		current_state	<= next_state;
		job_active	<= (next_state != D_IDLE);
	end
end

always_comb begin
	unique case (current_state)
		D_IDLE:		next_state = (cmd_start)			? D_WAIT	: D_IDLE;
		D_WAIT:		next_state = (npu_ready)			? D_STREAM	: D_WAIT;
		D_STREAM:	next_state = (beat_cnt == $bits(beat_cnt)'(TOTAL_BEATS - 1))	? D_RESULT	: D_STREAM;
		D_RESULT:	next_state = (npu_out_valid)			? D_IDLE	: D_RESULT;
		default:	next_state = D_IDLE;
	endcase
end

endmodule
