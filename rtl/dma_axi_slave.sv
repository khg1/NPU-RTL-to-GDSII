//=============================================================================
// dma_axi_slave  (aclk domain)
//
// AXI4 slave front end of the DMA controller. Signal set matches the
// CPU_RISC axi_if (no IDs). Bursts are INCR with 32-bit beats; AxSIZE and
// AxBURST are not decoded.
//
// Writes: every beat (SRAM data and CSRs alike) is pushed into the
//   aclk -> clk command FIFO, so the core domain sees writes in issue order:
//   a job's weights/activations/bias reach SRAM before the START behind them.
//   BRESP is returned once the beats are in the FIFO (posted writes).
//
// Reads: served from aclk-domain registers only — CSR mirrors, STATUS, and
//   RESULT shadows. The SRAM window is write-only and returns SLVERR.
//
// clk -> aclk crossing: done_toggle is a 2-flop synchronized toggle; its
//   edge captures npu_result, which is held stable by npu_core from before
//   the toggle flips until the master issues the next START.
//=============================================================================
module dma_axi_slave
	import dma_pkg::*;
#(
	parameter int GRID_DIM = 2,
	parameter int ACC_WIDTH = 32
)(
	input	logic						aclk, aresetn,

	// AXI4 slave
	input	logic						s_axi_awvalid,
	output	logic						s_axi_awready,
	input	logic	[31:0]					s_axi_awaddr,
	input	logic	[7:0]					s_axi_awlen,
	input	logic	[2:0]					s_axi_awsize,	// unused
	input	logic	[1:0]					s_axi_awburst,	// unused
	input	logic						s_axi_wvalid,
	output	logic						s_axi_wready,
	input	logic	[31:0]					s_axi_wdata,
	input	logic	[3:0]					s_axi_wstrb,
	input	logic						s_axi_wlast,
	output	logic						s_axi_bvalid,
	input	logic						s_axi_bready,
	output	logic	[1:0]					s_axi_bresp,
	input	logic						s_axi_arvalid,
	output	logic						s_axi_arready,
	input	logic	[31:0]					s_axi_araddr,
	input	logic	[7:0]					s_axi_arlen,
	input	logic	[2:0]					s_axi_arsize,	// unused
	input	logic	[1:0]					s_axi_arburst,	// unused
	output	logic						s_axi_rvalid,
	input	logic						s_axi_rready,
	output	logic	[31:0]					s_axi_rdata,
	output	logic	[1:0]					s_axi_rresp,
	output	logic						s_axi_rlast,

	// command FIFO, write side
	output	logic						cmd_wr_en,
	output	dma_cmd_t					cmd_wdata,
	input	logic						cmd_wfull,

	// from the core (clk) domain
	input	logic						done_toggle,
	input	logic	signed	[GRID_DIM-1:0][ACC_WIDTH-1:0]	npu_result
);

typedef	enum	logic [1:0]	{W_IDLE = 2'h0, W_DATA = 2'h1, W_RESP = 2'h2} wstate_t;
typedef	enum	logic		{R_IDLE = 1'b0, R_DATA = 1'b1} rstate_t;

wstate_t	current_wstate, next_wstate;
rstate_t	current_rstate, next_rstate;

logic	[31:0]	waddr, raddr;
logic	[7:0]	rremain;
logic		w_fire, r_fire, start_wr;

// aclk-domain copies of what the master wrote, for read-back
logic	[3:0]	cfg_q;
logic	[31:0]	scale_q;
logic	[SRAM_AW-1:0]	base_q;
logic		busy_q, done_q;

logic	[2:0]	done_sync;	// [1:0] synchronizer, [2] edge detect
logic		done_pulse;
logic	signed	[GRID_DIM-1:0][ACC_WIDTH-1:0]	result_q;

//===================== write channel =====================
assign s_axi_awready	= (current_wstate == W_IDLE);
assign s_axi_wready	= (current_wstate == W_DATA) && !cmd_wfull;
assign s_axi_bvalid	= (current_wstate == W_RESP);
assign s_axi_bresp	= 2'b00;

assign w_fire		= s_axi_wvalid && s_axi_wready;
assign cmd_wr_en	= w_fire;

always_comb begin
	cmd_wdata.is_csr	= waddr[12];
	cmd_wdata.addr		= waddr[12] ? SRAM_AW'(waddr[6:2]) : waddr[SRAM_AW+1:2];
	cmd_wdata.strb		= s_axi_wstrb;
	cmd_wdata.data		= s_axi_wdata;
end

assign start_wr = w_fire && cmd_wdata.is_csr && (cmd_wdata.addr == SRAM_AW'(CSR_CTRL)) && s_axi_wdata[0];

always_comb begin
	unique case (current_wstate)
		W_IDLE:		next_wstate = (s_axi_awvalid)		? W_DATA	: W_IDLE;
		W_DATA:		next_wstate = (w_fire && s_axi_wlast)	? W_RESP	: W_DATA;
		W_RESP:		next_wstate = (s_axi_bready)		? W_IDLE	: W_RESP;
		default:	next_wstate = W_IDLE;
	endcase
end

always_ff @(posedge aclk or negedge aresetn) begin
	if(!aresetn) begin
		current_wstate	<= W_IDLE;
		waddr		<= '0;
	end
	else begin
		current_wstate	<= next_wstate;
		if(s_axi_awvalid && s_axi_awready)	waddr <= s_axi_awaddr;
		else if(w_fire)				waddr <= waddr + 32'd4;
	end
end

//===================== read channel =====================
assign s_axi_arready	= (current_rstate == R_IDLE);
assign s_axi_rvalid	= (current_rstate == R_DATA);
assign s_axi_rlast	= (current_rstate == R_DATA) && (rremain == '0);
assign r_fire		= s_axi_rvalid && s_axi_rready;

always_comb begin
	unique case (current_rstate)
		R_IDLE:		next_rstate = (s_axi_arvalid)			? R_DATA	: R_IDLE;
		R_DATA:		next_rstate = (r_fire && (rremain == '0))	? R_IDLE	: R_DATA;
		default:	next_rstate = R_IDLE;
	endcase
end

always_ff @(posedge aclk or negedge aresetn) begin
	if(!aresetn) begin
		current_rstate	<= R_IDLE;
		raddr		<= '0;
		rremain		<= '0;
	end
	else begin
		current_rstate	<= next_rstate;
		if(s_axi_arvalid && s_axi_arready) begin
			raddr	<= s_axi_araddr;
			rremain	<= s_axi_arlen;
		end
		else if(r_fire) begin
			raddr	<= raddr + 32'd4;
			rremain	<= rremain - 1;
		end
	end
end

always_comb begin
	s_axi_rdata	= '0;
	s_axi_rresp	= 2'b00;
	if(!raddr[12])	s_axi_rresp = 2'b10;	// SLVERR: SRAM window is write-only
	else begin
		case (raddr[6:2])
			CSR_CFG:	s_axi_rdata = 32'(cfg_q);
			CSR_SCALE:	s_axi_rdata = scale_q;
			CSR_BASE:	s_axi_rdata = 32'(base_q);
			CSR_STATUS:	s_axi_rdata = {30'b0, done_q, busy_q};
			default:	;
		endcase
		for(int i = 0; i < GRID_DIM; i++)
			if(raddr[6:2] == CSR_RESULT + 5'(i))	s_axi_rdata = 32'(result_q[i]);
	end
end

//===================== CSR mirrors and status =====================
always_ff @(posedge aclk or negedge aresetn) begin
	if(!aresetn) begin
		cfg_q	<= '0;
		scale_q	<= '0;
		base_q	<= '0;
		busy_q	<= 0;
		done_q	<= 0;
	end
	else begin
		if(w_fire && cmd_wdata.is_csr) begin
			case (cmd_wdata.addr[4:0])
				CSR_CFG:	cfg_q	<= s_axi_wdata[3:0];
				CSR_SCALE:	scale_q	<= s_axi_wdata;
				CSR_BASE:	base_q	<= s_axi_wdata[SRAM_AW-1:0];
				default:	;
			endcase
		end
		if(start_wr) begin
			busy_q	<= 1;
			done_q	<= 0;
		end
		else if(done_pulse) begin
			busy_q	<= 0;
			done_q	<= 1;
		end
	end
end

//===================== clk -> aclk: done toggle + result capture =====================
always_ff @(posedge aclk or negedge aresetn) begin
	if(!aresetn)	done_sync <= '0;
	else		done_sync <= {done_sync[1:0], done_toggle};
end

assign done_pulse = done_sync[2] ^ done_sync[1];

always_ff @(posedge aclk or negedge aresetn) begin
	if(!aresetn)		result_q <= '0;
	else if(done_pulse)	result_q <= npu_result;
end

endmodule
