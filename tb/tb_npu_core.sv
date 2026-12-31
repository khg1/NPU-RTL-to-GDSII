`timescale 1ns/1ps
//=============================================================================
// tb_npu_core — self-checking end-to-end testbench for npu_core
//
// Drives the documented transaction protocol. Beat packing follows the
// parameters (default 2x2 with 16-bit beats = 5 beats):
//   WT_BEATS   : weights, row-major, DATA_WIDTH/WT_WIDTH weights per beat
//                (lowest byte = lowest column index)
//   ACT_BEATS  : activations, DATA_WIDTH/ACT_WIDTH per beat (lowest byte =
//                lowest lane)
//   BIAS_BEATS : bias, one sign-extended Q8.8 word per beat
// then waits for the one-cycle out_valid pulse and compares data_out against
// npu_ref_pkg (software model of the whole pipeline).
//
// 8x8 regression: make tb_npu TB_PARAMS="-GGRID_DIM=8 -GDATA_WIDTH=32"
//
// Every test prints the input stimulus, the expected output, the actual
// output, and PASS/FAIL per lane. valid-gap and back-to-back transactions
// are exercised as well.
//
// NOTE: run from the Simulation/ directory so ../LUT/lut/*.hex resolves for
// both the DUT and this testbench.
//=============================================================================
module tb_npu_core #(
	parameter int GRID_DIM		= 2,
	parameter int DATA_WIDTH	= 16
)();

	import npu_ref_pkg::*;

	localparam int WT_WIDTH		= 8;
	localparam int ACT_WIDTH	= 8;
	localparam int ACC_WIDTH	= 32;
	localparam int CLK_PERIOD	= 10;
	localparam int NUM_RANDOM_TESTS	= 10;

	localparam int WTS_PER_BEAT	= DATA_WIDTH / WT_WIDTH;
	localparam int WT_BEATS_PER_ROW	= GRID_DIM / WTS_PER_BEAT;
	localparam int WT_BEATS		= GRID_DIM * WT_BEATS_PER_ROW;
	localparam int ACTS_PER_BEAT	= DATA_WIDTH / ACT_WIDTH;
	localparam int ACT_BEATS	= GRID_DIM / ACTS_PER_BEAT;
	localparam int BIAS_BEATS	= GRID_DIM;
	localparam int TOTAL_BEATS	= WT_BEATS + ACT_BEATS + BIAS_BEATS;

	// Saturation tests push mac + bias past Q8.8 at any GRID_DIM; the bias
	// must still fit in one DATA_WIDTH beat.
	localparam int SAT_BIAS		= 16384;

	logic						clk, resetn, valid;
	logic	signed	[DATA_WIDTH-1:0]		data_in;
	logic	[1:0]					vec_op_sel, act_fn_sel;
	logic	signed	[ACC_WIDTH-1:0]			vect_scale;
	logic	signed	[GRID_DIM-1:0][ACC_WIDTH-1:0]	data_out;
	logic						out_valid, ready;

	// Test stimulus / reference (plain ints so all arithmetic is signed)
	int	W	[GRID_DIM][GRID_DIM];	// [row][col]
	int	acts	[GRID_DIM];
	int	bias	[GRID_DIM];		// must fit in DATA_WIDTH bits, signed
	int	expected[GRID_DIM];
	int	actual	[GRID_DIM];

	int	test_count = 0;
	int	pass_count = 0;
	int	fail_count = 0;

	npu_core #(
		.DATA_WIDTH(DATA_WIDTH),
		.GRID_DIM(GRID_DIM),
		.WT_WIDTH(WT_WIDTH),
		.ACT_WIDTH(ACT_WIDTH),
		.ACC_WIDTH(ACC_WIDTH)
	) dut (
		.clk(clk),
		.resetn(resetn),
		.data_in(data_in),
		.vec_op_sel(vec_op_sel),
		.act_fn_sel(act_fn_sel),
		.valid(valid),
		.vect_scale(vect_scale),
		.data_out(data_out),
		.out_valid(out_valid),
		.ready(ready)
	);

	initial begin
		clk = 0;
		forever #(CLK_PERIOD/2) clk = ~clk;
	end

	initial load_luts();

	// Watchdog
	initial begin
		#5_000_000;
		$display("[TB] TIMEOUT — simulation hung");
		$finish;
	end

	//====================== reference model ======================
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

	//====================== transaction driver ======================
	// max_gap > 0 inserts random idle cycles (valid = 0) between beats to
	// verify that beats are qualified by valid.
	task automatic send_transaction(input logic [1:0] vec_op,
	                                input logic [1:0] act_fn,
	                                input int scale_v,
	                                input int max_gap);
		logic [DATA_WIDTH-1:0]	beats [0:TOTAL_BEATS-1];
		int			k = 0;

		// pack weights: WT_BEATS_PER_ROW beats per row, lowest byte = lowest column
		for (int r = 0; r < GRID_DIM; r++)
			for (int h = 0; h < WT_BEATS_PER_ROW; h++) begin
				logic [DATA_WIDTH-1:0] b = '0;
				for (int j = 0; j < WTS_PER_BEAT; j++)
					b[j*WT_WIDTH +: WT_WIDTH] = WT_WIDTH'(W[r][h*WTS_PER_BEAT + j]);
				beats[k++] = b;
			end
		// pack activations: lowest byte = lowest lane
		for (int h = 0; h < ACT_BEATS; h++) begin
			logic [DATA_WIDTH-1:0] b = '0;
			for (int j = 0; j < ACTS_PER_BEAT; j++)
				b[j*ACT_WIDTH +: ACT_WIDTH] = ACT_WIDTH'(acts[h*ACTS_PER_BEAT + j]);
			beats[k++] = b;
		end
		// pack bias: one word per beat, sign-extended by npu_core
		for (int i = 0; i < GRID_DIM; i++)
			beats[k++] = DATA_WIDTH'(bias[i]);

		vec_op_sel	= vec_op;
		act_fn_sel	= act_fn;
		vect_scale	= scale_v;

		do @(negedge clk); while (!ready);
		for (int b = 0; b < TOTAL_BEATS; b++) begin
			valid	= 1;
			data_in	= beats[b];
			@(negedge clk);
			if ((max_gap > 0) && (b < TOTAL_BEATS-1)) begin
				int gap = $urandom_range(0, max_gap);
				if (gap > 0) begin
					valid = 0;
					repeat (gap) @(negedge clk);
				end
			end
		end
		valid = 0;

		wait (out_valid === 1);
		for (int c = 0; c < GRID_DIM; c++)
			actual[c] = int'(data_out[c]);
	endtask

	//====================== reporting ======================
	task automatic check_and_report(string test_name,
	                                input logic [1:0] vec_op,
	                                input logic [1:0] act_fn,
	                                input int scale_v);
		string	s;
		bit	test_ok = 1;

		test_count++;
		compute_expected(vec_op, act_fn, scale_v);

		$display("\n[TEST %0d] %s  (vec_op=%s, act_fn=%s%s)",
			test_count, test_name, vec_op_name(vec_op), act_fn_name(act_fn),
			(vec_op == 2'b10) ? $sformatf(", scale=%0d", scale_v) : "");
		$display("  weight matrix W[row][0..%0d]:", GRID_DIM-1);
		for (int r = 0; r < GRID_DIM; r++) begin
			s = $sformatf("    row %0d:", r);
			for (int c = 0; c < GRID_DIM; c++)
				s = {s, $sformatf(" %5d", W[r][c])};
			$display("%s", s);
		end
		s = "  activations :";
		for (int r = 0; r < GRID_DIM; r++)	s = {s, $sformatf(" %6d", acts[r])};
		$display("%s", s);
		s = "  bias        :";
		for (int c = 0; c < GRID_DIM; c++)	s = {s, $sformatf(" %6d", bias[c])};
		$display("%s", s);

		$display("  %-5s %12s %12s   %s", "lane", "expected", "actual", "status");
		for (int c = 0; c < GRID_DIM; c++) begin
			if (actual[c] === expected[c])
				$display("  %-5d %12d %12d   PASS", c, expected[c], actual[c]);
			else begin
				$display("  %-5d %12d %12d   FAIL", c, expected[c], actual[c]);
				test_ok = 0;
			end
		end

		// out_valid must be a single-cycle pulse (first negedge after the
		// wait() is still inside the pulse, so check one full cycle later)
		@(negedge clk);
		@(negedge clk);
		if (out_valid !== 0) begin
			$display("  out_valid longer than one cycle => FAIL");
			test_ok = 0;
		end

		if (test_ok) begin
			pass_count++;
			$display("  => TEST PASSED");
		end else begin
			fail_count++;
			$display("  => TEST FAILED");
		end
	endtask

	task automatic run_test(string test_name,
	                        input logic [1:0] vec_op,
	                        input logic [1:0] act_fn,
	                        input int scale_v,
	                        input int max_gap);
		send_transaction(vec_op, act_fn, scale_v, max_gap);
		check_and_report(test_name, vec_op, act_fn, scale_v);
	endtask

	//====================== test sequence ======================
	initial begin
		$display("========================================");
		$display("  NPU Core Testbench (%0dx%0d, %0d-bit beats, %0d beats/txn)",
			GRID_DIM, GRID_DIM, DATA_WIDTH, TOTAL_BEATS);
		$display("========================================");

		resetn = 0; valid = 0; data_in = '0;
		vec_op_sel = '0; act_fn_sel = '0; vect_scale = '0;
		repeat (4) @(negedge clk);
		resetn = 1;

		// Test 1: RELU + bias ADD, small mixed-sign values.
		// Some lanes go negative before RELU and must clamp to 0.
		foreach (W[r,c])	W[r][c] = ((r + c) % 7) - 3;
		foreach (acts[r])	acts[r] = (r % 3) - 1;
		foreach (bias[c])	bias[c] = (c - 4) * 512;
		run_test("RELU + bias ADD (mixed signs)", 2'b00, 2'b00, 0, 0);

		// Test 2: GELU + bias ADD, results spread across the Q8.8 range
		foreach (W[r,c])	W[r][c] = (c - 3) * 2;
		foreach (acts[r])	acts[r] = r + 1;
		foreach (bias[c])	bias[c] = (c - 4) * 300;
		run_test("GELU + bias ADD", 2'b00, 2'b01, 0, 0);

		// Test 3: SIGMOID + bias ADD
		foreach (W[r,c])	W[r][c] = ((r * c) % 5) - 2;
		foreach (acts[r])	acts[r] = 2 - r;
		foreach (bias[c])	bias[c] = (c - 4) * 700;
		run_test("SIGMOID + bias ADD", 2'b00, 2'b10, 0, 0);

		// Test 4: positive saturation — mac + bias > Q_MAX, RELU passes Q_MAX
		foreach (W[r,c])	W[r][c] = 127;
		foreach (acts[r])	acts[r] = 127;
		foreach (bias[c])	bias[c] = SAT_BIAS;
		run_test($sformatf("positive saturation (mac + bias = %0d -> 32767)",
			GRID_DIM*127*127 + SAT_BIAS), 2'b00, 2'b00, 0, 0);

		// Test 5: negative saturation — mac + bias < Q_MIN, RELU clamps to 0
		foreach (W[r,c])	W[r][c] = 127;
		foreach (acts[r])	acts[r] = -128;
		foreach (bias[c])	bias[c] = -SAT_BIAS;
		run_test($sformatf("negative saturation (mac + bias = %0d -> -32768 -> RELU 0)",
			-GRID_DIM*128*127 - SAT_BIAS), 2'b00, 2'b00, 0, 0);

		// Test 6: vector MUL (bias as Q8.8 gain on the accumulator)
		foreach (W[r,c])	W[r][c] = c - 3;
		foreach (acts[r])	acts[r] = 3;
		foreach (bias[c])	bias[c] = 128;		// 0.5 in Q8.8
		run_test("vector MUL (gain 0.5) + RELU", 2'b01, 2'b00, 0, 0);

		// Test 7: vector SCALE (bias * vect_scale, accumulator unused)
		foreach (W[r,c])	W[r][c] = r - c;
		foreach (acts[r])	acts[r] = r + 2;
		foreach (bias[c])	bias[c] = (c + 1) * 1000;
		run_test("vector SCALE (x1.5) + GELU", 2'b10, 2'b01, 384, 0);

		// Test 8: back-to-back transactions
		foreach (W[r,c])	W[r][c] = ((r * 2 + c) % 9) - 4;
		foreach (acts[r])	acts[r] = (r % 4) - 2;
		foreach (bias[c])	bias[c] = c * 200 - 800;
		run_test("back-to-back txn 1/2", 2'b00, 2'b00, 0, 0);
		foreach (W[r,c])	W[r][c] = ((r + 3*c) % 11) - 5;
		foreach (acts[r])	acts[r] = 3 - (r % 5);
		foreach (bias[c])	bias[c] = 600 - c * 150;
		run_test("back-to-back txn 2/2", 2'b00, 2'b10, 0, 0);

		// Test 9: valid gaps — random idle cycles between beats
		foreach (W[r,c])	W[r][c] = ((r + c) % 7) - 3;
		foreach (acts[r])	acts[r] = (r % 3) - 1;
		foreach (bias[c])	bias[c] = (c - 4) * 512;
		run_test("valid-gap stress (same stimulus as test 1)", 2'b00, 2'b00, 0, 3);

		// Tests 10..: random regression over all activation functions
		for (int t = 0; t < NUM_RANDOM_TESTS; t++) begin
			// declared, then assigned: an initializer on a static
			// variable runs once, not on every iteration
			logic [1:0] fn;
			fn = 2'($urandom_range(0, 2));
			foreach (W[r,c])	W[r][c] = $urandom_range(0, 255) - 128;
			foreach (acts[r])	acts[r] = $urandom_range(0, 255) - 128;
			foreach (bias[c])	bias[c] = $urandom_range(0, 4096) - 2048;
			run_test($sformatf("random stimulus %0d", t), 2'b00, fn,
			         0, $urandom_range(0, 2));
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
