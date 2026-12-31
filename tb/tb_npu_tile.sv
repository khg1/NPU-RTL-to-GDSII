`timescale 1ns/1ps
//=============================================================================
// tb_npu_tile — self-checking testbench for the physical-design top
//
// Plays the AXI4 master (the CPU_RISC core's role): writes each job's beats
// into the SRAM window, programs CFG / SCALE / BASE, writes CTRL.start,
// polls STATUS.done, reads RESULT, and compares against npu_ref_pkg.
// aclk and clk run at unrelated periods, so every transfer crosses the
// command FIFO and the done-toggle synchronizer.
//
// Also checks: CSR reset values and read-back, SLVERR on SRAM-window reads,
// a job at a non-zero BASE, queueing the next job while one is running (the
// command FIFO is not drained mid-job, so it fills and back-pressures
// WREADY), and that npu_core's clock is gated between jobs.
//
// AXI driving: inputs change on negedge aclk. The slave's READY / VALID /
// RDATA outputs come from its registers, so a READY seen at a negedge still
// holds at the next posedge, where the handshake completes.
//
// The OpenRAM model prints a line per SRAM access; that is expected.
//
// NOTE: run from Simulation/ so ../LUT/lut/*.hex resolves.
//=============================================================================
module tb_npu_tile #(
	parameter int GRID_DIM		= 2,
	parameter int ACLK_PERIOD	= 23,	// AXI clock, ~43 MHz
	parameter int CLK_PERIOD	= 10	// core clock, 100 MHz (SRAM model needs > 6 ns)
)();

	import dma_pkg::*;
	import npu_ref_pkg::*;

	localparam int WT_WIDTH		= 8;
	localparam int ACC_WIDTH	= 32;
	localparam int BEAT_WIDTH	= GRID_DIM * WT_WIDTH;		// one weight row per beat
	localparam int TOTAL_BEATS	= GRID_DIM + 1 + GRID_DIM;	// weights, acts, bias
	localparam int NUM_RANDOM_TESTS	= 8;
	localparam int SAT_BIAS		= 16384;

	typedef logic [31:0] word_q_t [$];

	logic		aclk, clk, rst_n;

	logic		s_axi_awvalid, s_axi_awready;
	logic	[31:0]	s_axi_awaddr;
	logic	[7:0]	s_axi_awlen;
	logic	[2:0]	s_axi_awsize;
	logic	[1:0]	s_axi_awburst;
	logic		s_axi_wvalid, s_axi_wready;
	logic	[31:0]	s_axi_wdata;
	logic	[3:0]	s_axi_wstrb;
	logic		s_axi_wlast;
	logic		s_axi_bvalid, s_axi_bready;
	logic	[1:0]	s_axi_bresp;
	logic		s_axi_arvalid, s_axi_arready;
	logic	[31:0]	s_axi_araddr;
	logic	[7:0]	s_axi_arlen;
	logic	[2:0]	s_axi_arsize;
	logic	[1:0]	s_axi_arburst;
	logic		s_axi_rvalid, s_axi_rready;
	logic	[31:0]	s_axi_rdata;
	logic	[1:0]	s_axi_rresp;
	logic		s_axi_rlast;

	// Test stimulus / reference (plain ints so all arithmetic is signed)
	int	W	[GRID_DIM][GRID_DIM];	// [row][col]
	int	acts	[GRID_DIM];
	int	bias	[GRID_DIM];		// must fit in BEAT_WIDTH bits, signed
	int	expected[GRID_DIM];

	int	test_count = 0;
	int	pass_count = 0;
	int	fail_count = 0;
	int	wr_stall_cycles = 0;		// aclk cycles with WVALID && !WREADY
	int	npu_clk_edges = 0;

	npu_tile #(
		.GRID_DIM(GRID_DIM)
	) dut (.*);

	initial begin
		aclk = 0;
		forever #(ACLK_PERIOD/2.0) aclk = ~aclk;
	end

	initial begin
		clk = 0;
		forever #(CLK_PERIOD/2.0) clk = ~clk;
	end

	initial load_luts();

	always @(posedge dut.npu_clk) npu_clk_edges++;

	// Watchdog
	initial begin
		#5_000_000;
		$display("[TB] TIMEOUT — simulation hung");
		$finish;
	end

	//====================== AXI master ======================
	function automatic logic [31:0] csr_addr(input logic [4:0] idx);
		return 32'h1000 | (32'(idx) << 2);
	endfunction

	task automatic axi_write(input logic [31:0] addr, input word_q_t data,
	                         output logic [1:0] resp);
		@(negedge aclk);
		s_axi_awaddr	= addr;
		s_axi_awlen	= 8'(data.size() - 1);
		s_axi_awsize	= 3'b010;		// 4 bytes per beat
		s_axi_awburst	= 2'b01;		// INCR
		s_axi_awvalid	= 1;
		while (!s_axi_awready) @(negedge aclk);
		@(negedge aclk);
		s_axi_awvalid	= 0;

		for (int i = 0; i < data.size(); i++) begin
			s_axi_wdata	= data[i];
			s_axi_wstrb	= 4'hF;
			s_axi_wlast	= (i == data.size() - 1);
			s_axi_wvalid	= 1;
			while (!s_axi_wready) begin
				wr_stall_cycles++;
				@(negedge aclk);
			end
			@(negedge aclk);
		end
		s_axi_wvalid	= 0;
		s_axi_wlast	= 0;

		s_axi_bready	= 1;
		while (!s_axi_bvalid) @(negedge aclk);
		resp		= s_axi_bresp;
		@(negedge aclk);
		s_axi_bready	= 0;
	endtask

	// rlast_ok is cleared if RLAST is not high on exactly the last beat
	task automatic axi_read(input logic [31:0] addr, input int len,
	                        output word_q_t data, output logic [1:0] resp,
	                        output bit rlast_ok);
		data		= {};
		resp		= 2'b00;
		rlast_ok	= 1;
		@(negedge aclk);
		s_axi_araddr	= addr;
		s_axi_arlen	= 8'(len - 1);
		s_axi_arsize	= 3'b010;
		s_axi_arburst	= 2'b01;
		s_axi_arvalid	= 1;
		while (!s_axi_arready) @(negedge aclk);
		@(negedge aclk);
		s_axi_arvalid	= 0;

		s_axi_rready	= 1;
		for (int i = 0; i < len; i++) begin
			while (!s_axi_rvalid) @(negedge aclk);
			data.push_back(s_axi_rdata);
			if (s_axi_rresp != 2'b00)		resp = s_axi_rresp;
			if (s_axi_rlast !== (i == len - 1))	rlast_ok = 0;
			@(negedge aclk);
		end
		s_axi_rready	= 0;
	endtask

	task automatic csr_write(input logic [4:0] idx, input logic [31:0] value);
		word_q_t	q;
		logic [1:0]	resp;
		q.push_back(value);
		axi_write(csr_addr(idx), q, resp);
	endtask

	task automatic csr_read(input logic [4:0] idx, output logic [31:0] value);
		word_q_t	q;
		logic [1:0]	resp;
		bit		rlast_ok;
		axi_read(csr_addr(idx), 1, q, resp, rlast_ok);
		value = q[0];
	endtask

	//====================== job helpers ======================
	function automatic void compute_expected(input logic [1:0] vec_op,
	                                         input logic [1:0] act_fn,
	                                         input int scale_v);
		for (int c = 0; c < GRID_DIM; c++) begin
			longint	mac = 0;
			for (int r = 0; r < GRID_DIM; r++)
				mac += acts[r] * W[r][c];
			expected[c] = ref_lane(vec_op, act_fn, mac, bias[c], scale_v);
		end
	endfunction

	// Beats as SRAM words: one weight row, then the activations, then one
	// bias per word. The DMA uses the low BEAT_WIDTH bits of each word.
	function automatic word_q_t pack_beats();
		word_q_t		q;
		logic [BEAT_WIDTH-1:0]	b;
		for (int r = 0; r < GRID_DIM; r++) begin
			for (int c = 0; c < GRID_DIM; c++)
				b[c*WT_WIDTH +: WT_WIDTH] = WT_WIDTH'(W[r][c]);
			q.push_back(32'(b));
		end
		for (int r = 0; r < GRID_DIM; r++)
			b[r*WT_WIDTH +: WT_WIDTH] = WT_WIDTH'(acts[r]);
		q.push_back(32'(b));
		for (int c = 0; c < GRID_DIM; c++)
			q.push_back(32'(BEAT_WIDTH'(bias[c])));
		return q;
	endfunction

	// Beats into SRAM at word address base, then CFG / SCALE / BASE as one
	// 3-beat burst. Does not start the job.
	task automatic load_job(input int base, input logic [1:0] vec_op,
	                        input logic [1:0] act_fn, input int scale_v,
	                        output bit ok);
		word_q_t	q;
		logic [1:0]	resp_data, resp_csr;
		axi_write(32'(base) << 2, pack_beats(), resp_data);
		q.push_back({28'b0, act_fn, vec_op});
		q.push_back(32'(scale_v));
		q.push_back(32'(base));
		axi_write(csr_addr(CSR_CFG), q, resp_csr);
		ok = (resp_data == 2'b00) && (resp_csr == 2'b00);
	endtask

	// Writes START and checks STATUS reads busy right after. ok is cleared
	// on a bad response or status.
	task automatic start_job(output bit ok);
		logic [31:0]	st;
		csr_write(CSR_CTRL, 32'h1);
		csr_read(CSR_STATUS, st);
		ok = (st[1:0] == 2'b01);
		if (!ok)	$display("  STATUS after START = %b (expected busy=1, done=0)", st[1:0]);
	endtask

	task automatic wait_done(output bit ok);
		logic [31:0]	st;
		int		polls = 0;
		do begin
			csr_read(CSR_STATUS, st);
			polls++;
		end while (!st[1] && (polls < 1000));
		ok = (st[1:0] == 2'b10);
		if (!ok)	$display("  STATUS = %b after %0d polls (expected done=1, busy=0)", st[1:0], polls);
	endtask

	// Reads RESULT[0..GRID_DIM-1] as one burst and compares with exp.
	task automatic check_results(input int exp [GRID_DIM], inout bit test_ok);
		word_q_t	q;
		logic [1:0]	resp;
		bit		rlast_ok;
		axi_read(csr_addr(CSR_RESULT), GRID_DIM, q, resp, rlast_ok);
		if (resp !== 2'b00 || !rlast_ok) begin
			$display("  RESULT burst: RRESP=%b, RLAST %s => FAIL", resp, rlast_ok ? "ok" : "wrong");
			test_ok = 0;
		end
		$display("  %-5s %12s %12s   %s", "lane", "expected", "actual", "status");
		for (int c = 0; c < GRID_DIM; c++) begin
			int actual = int'(q[c]);
			if (actual === exp[c])
				$display("  %-5d %12d %12d   PASS", c, exp[c], actual);
			else begin
				$display("  %-5d %12d %12d   FAIL", c, exp[c], actual);
				test_ok = 0;
			end
		end
	endtask

	//====================== reporting ======================
	task automatic begin_test(string test_name);
		test_count++;
		$display("\n[TEST %0d] %s", test_count, test_name);
	endtask

	task automatic end_test(input bit test_ok);
		if (test_ok) begin
			pass_count++;
			$display("  => TEST PASSED");
		end else begin
			fail_count++;
			$display("  => TEST FAILED");
		end
	endtask

	task automatic show_stimulus(input logic [1:0] vec_op, input logic [1:0] act_fn,
	                             input int scale_v, input int base);
		string s;
		$display("  vec_op=%s, act_fn=%s%s, BASE=%0d", vec_op_name(vec_op), act_fn_name(act_fn),
			(vec_op == 2'b10) ? $sformatf(", scale=%0d", scale_v) : "", base);
		for (int r = 0; r < GRID_DIM; r++) begin
			s = $sformatf("  W row %0d     :", r);
			for (int c = 0; c < GRID_DIM; c++)	s = {s, $sformatf(" %6d", W[r][c])};
			$display("%s", s);
		end
		s = "  activations :";
		for (int r = 0; r < GRID_DIM; r++)	s = {s, $sformatf(" %6d", acts[r])};
		$display("%s", s);
		s = "  bias        :";
		for (int c = 0; c < GRID_DIM; c++)	s = {s, $sformatf(" %6d", bias[c])};
		$display("%s", s);
	endtask

	// One complete job: load, start, wait, check.
	task automatic run_job(string test_name, input int base, input logic [1:0] vec_op,
	                       input logic [1:0] act_fn, input int scale_v);
		bit ok, test_ok = 1;
		begin_test(test_name);
		show_stimulus(vec_op, act_fn, scale_v, base);
		compute_expected(vec_op, act_fn, scale_v);
		load_job(base, vec_op, act_fn, scale_v, ok);
		if (!ok) begin	$display("  write response not OKAY => FAIL");	test_ok = 0;	end
		start_job(ok);	test_ok &= ok;
		wait_done(ok);	test_ok &= ok;
		check_results(expected, test_ok);
		end_test(test_ok);
	endtask

	//====================== test sequence ======================
	initial begin
		logic [31:0]	v;
		word_q_t	q;
		logic [1:0]	resp;
		bit		ok, rlast_ok, test_ok;
		int		exp_a [GRID_DIM];
		int		exp_b [GRID_DIM];
		int		edges;

		$display("========================================");
		$display("  NPU Tile Testbench (%0dx%0d, aclk %0d ns, clk %0d ns)",
			GRID_DIM, GRID_DIM, ACLK_PERIOD, CLK_PERIOD);
		$display("========================================");

		rst_n = 0;
		s_axi_awvalid = 0; s_axi_awaddr = '0; s_axi_awlen = '0; s_axi_awsize = '0; s_axi_awburst = '0;
		s_axi_wvalid = 0; s_axi_wdata = '0; s_axi_wstrb = '0; s_axi_wlast = 0;
		s_axi_bready = 0;
		s_axi_arvalid = 0; s_axi_araddr = '0; s_axi_arlen = '0; s_axi_arsize = '0; s_axi_arburst = '0;
		s_axi_rready = 0;
		repeat (5) @(negedge aclk);
		rst_n = 1;
		repeat (5) @(negedge aclk);

		// Test 1: CSR reset values
		begin_test("CSR reset values");
		test_ok = 1;
		axi_read(csr_addr(CSR_CFG), 4, q, resp, rlast_ok);	// CFG, SCALE, BASE, STATUS
		$display("  CFG=%h SCALE=%h BASE=%h STATUS=%h", q[0], q[1], q[2], q[3]);
		if (q[0] !== 0 || q[1] !== 0 || q[2] !== 0 || q[3] !== 0 || resp !== 2'b00 || !rlast_ok)
			test_ok = 0;
		end_test(test_ok);

		// Test 2: SRAM window is write-only
		begin_test("SRAM-window read returns SLVERR");
		axi_read(32'h0000_0010, 2, q, resp, rlast_ok);
		$display("  RRESP=%b (expected 10)", resp);
		end_test(resp === 2'b10 && rlast_ok);

		// Test 3: CSR write / read-back (burst both ways)
		begin_test("CSR read-back");
		q = {};
		q.push_back(32'h0000_0009);	// CFG: act_fn=SIGMOID (10), vec_op=MUL (01)
		q.push_back(32'hFFFF_FE80);	// SCALE: -384
		q.push_back(32'h0000_0042);	// BASE
		axi_write(csr_addr(CSR_CFG), q, resp);
		test_ok = (resp === 2'b00);
		axi_read(csr_addr(CSR_CFG), 3, q, resp, rlast_ok);
		$display("  CFG=%h SCALE=%h BASE=%h", q[0], q[1], q[2]);
		if (q[0] !== 32'h9 || q[1] !== 32'hFFFF_FE80 || q[2] !== 32'h42 || resp !== 2'b00 || !rlast_ok)
			test_ok = 0;
		end_test(test_ok);

		// Tests 4..: single jobs through AXI -> FIFO -> SRAM -> npu_core
		foreach (W[r,c])	W[r][c] = ((r + c) % 7) - 3;
		foreach (acts[r])	acts[r] = (r % 3) - 1;
		foreach (bias[c])	bias[c] = (c - 4) * 512;
		run_job("RELU + bias ADD (mixed signs)", 0, 2'b00, 2'b00, 0);

		foreach (W[r,c])	W[r][c] = (c - 3) * 2;
		foreach (acts[r])	acts[r] = r + 1;
		foreach (bias[c])	bias[c] = (c - 4) * 300;
		run_job("GELU + bias ADD", 0, 2'b00, 2'b01, 0);

		foreach (W[r,c])	W[r][c] = ((r * c) % 5) - 2;
		foreach (acts[r])	acts[r] = 2 - r;
		foreach (bias[c])	bias[c] = (c - 4) * 700;
		run_job("SIGMOID + bias ADD", 0, 2'b00, 2'b10, 0);

		foreach (W[r,c])	W[r][c] = c - 3;
		foreach (acts[r])	acts[r] = 3;
		foreach (bias[c])	bias[c] = 128;		// 0.5 in Q8.8
		run_job("vector MUL (gain 0.5) + RELU", 0, 2'b01, 2'b00, 0);

		foreach (W[r,c])	W[r][c] = r - c;
		foreach (acts[r])	acts[r] = r + 2;
		foreach (bias[c])	bias[c] = (c + 1) * 1000;
		run_job("vector SCALE (x1.5) + GELU", 0, 2'b10, 2'b01, 384);

		foreach (W[r,c])	W[r][c] = 127;
		foreach (acts[r])	acts[r] = 127;
		foreach (bias[c])	bias[c] = SAT_BIAS;
		run_job("positive saturation + RELU", 0, 2'b00, 2'b00, 0);

		foreach (W[r,c])	W[r][c] = 127;
		foreach (acts[r])	acts[r] = -128;
		foreach (bias[c])	bias[c] = -SAT_BIAS;
		run_job("negative saturation + RELU", 0, 2'b00, 2'b00, 0);

		// Job at a high BASE (exercises the descriptor and SRAM addressing)
		foreach (W[r,c])	W[r][c] = ((r * 2 + c) % 9) - 4;
		foreach (acts[r])	acts[r] = (r % 4) - 2;
		foreach (bias[c])	bias[c] = c * 200 - 800;
		run_job("job at BASE = 200", 200, 2'b00, 2'b10, 0);

		// npu_core's clock must be stopped between jobs
		begin_test("npu_core clock gated while idle");
		edges = npu_clk_edges;
		repeat (20) @(negedge aclk);
		$display("  npu_clk edges in 20 idle aclk cycles: %0d (expected 0)", npu_clk_edges - edges);
		end_test(npu_clk_edges == edges);

		// Queue job B behind job A's START. One 12-beat burst from CTRL
		// writes START (job A), then B's CFG / SCALE / BASE, then 8 writes to
		// unused CSR addresses (ignored). The engine stops draining the FIFO
		// once it decodes START, so the entries behind it fill the depth-8
		// FIFO and the last beats stall on WREADY until A finishes. A must
		// still run with its own CFG; B then runs with the queued one.
		// Stalling needs job A (~31 clk) to outlast ~10 aclk of burst; true
		// for the default clock periods.
		begin_test("queue next job while busy (FIFO back-pressure)");
		test_ok = 1;
		foreach (W[r,c])	W[r][c] = ((r + 3*c) % 11) - 5;
		foreach (acts[r])	acts[r] = 3 - (r % 5);
		foreach (bias[c])	bias[c] = 600 - c * 150;
		compute_expected(2'b00, 2'b00, 0);
		exp_a = expected;
		load_job(16, 2'b00, 2'b00, 0, ok);	test_ok &= ok;

		foreach (W[r,c])	W[r][c] = (r + 1) * (c - 1);
		foreach (acts[r])	acts[r] = 5 - r;
		foreach (bias[c])	bias[c] = 256;
		compute_expected(2'b01, 2'b10, 0);
		exp_b = expected;

		q = {};
		q.push_back(32'h1);			// CTRL: start job A
		q.push_back({28'b0, 2'b10, 2'b01});	// CFG for B: SIGMOID, MUL
		q.push_back(32'h0);			// SCALE for B
		q.push_back(32'd48);			// BASE for B
		repeat (8) q.push_back(32'h0);		// unused CSR addresses
		wr_stall_cycles = 0;
		axi_write(csr_addr(CSR_CTRL), q, resp);
		$display("  WREADY stall cycles behind START: %0d (expected > 0)", wr_stall_cycles);
		if (resp !== 2'b00 || wr_stall_cycles == 0)	test_ok = 0;

		wait_done(ok);				test_ok &= ok;
		$display("  job A (ADD + RELU, BASE=16):");
		check_results(exp_a, test_ok);

		axi_write(32'd48 << 2, pack_beats(), resp);
		if (resp !== 2'b00)			test_ok = 0;
		start_job(ok);				test_ok &= ok;
		wait_done(ok);				test_ok &= ok;
		$display("  job B (MUL + SIGMOID, BASE=48):");
		check_results(exp_b, test_ok);
		end_test(test_ok);

		// Random jobs: random BASE, vector op and activation
		for (int t = 0; t < NUM_RANDOM_TESTS; t++) begin
			// declared, then assigned: an initializer on a static
			// variable runs once, not on every iteration
			logic [1:0] op, fn;
			op = 2'($urandom_range(0, 2));
			fn = 2'($urandom_range(0, 2));
			foreach (W[r,c])	W[r][c] = $urandom_range(0, 255) - 128;
			foreach (acts[r])	acts[r] = $urandom_range(0, 255) - 128;
			foreach (bias[c])	bias[c] = $urandom_range(0, 4096) - 2048;
			run_job($sformatf("random job %0d", t), $urandom_range(0, 256 - TOTAL_BEATS),
			        op, fn, $urandom_range(0, 1024) - 512);
		end

		$display("\n========================================");
		$display("  Test Summary");
		$display("========================================");
		$display("Total Tests: %0d", test_count);
		$display("Passed:      %0d", pass_count);
		$display("Failed:      %0d", fail_count);
		if (fail_count == 0)	$display("\n*** ALL TESTS PASSED ***");
		else			$display("\n*** SOME TESTS FAILED ***");
		$display("========================================\n");
		$finish;
	end

endmodule
