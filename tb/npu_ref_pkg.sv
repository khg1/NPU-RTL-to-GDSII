//=============================================================================
// npu_ref_pkg — software reference model of the npu_core datapath
//
// Shared by tb_npu_core and tb_npu_tile. Per output lane c:
//   mac     = sum_r act[r] * W[r][c]                 (computed by the caller)
//   vec     = ADD:   sat_q88(bias + mac)
//             MUL:   sat_q88((bias * mac)   >>> 8)
//             SCALE: sat_q88((bias * scale) >>> 8)
//   out     = RELU / GELU / SIGMOID (LUT + linear interpolation, same hex
//             files and index scheme as the RTL)
//
// Call load_luts() once before using ref_lane(). Run from Simulation/ so
// ../LUT/lut/*.hex resolves.
//=============================================================================
package npu_ref_pkg;

localparam int Q_MAX = 32767;
localparam int Q_MIN = -32768;

logic signed [15:0]	lut_gelu	[0:255];
logic signed [15:0]	lut_sigmoid	[0:255];

task automatic load_luts();
	$readmemh("../LUT/lut/gelu_q88.hex", lut_gelu);
	$readmemh("../LUT/lut/sigmoid_q88.hex", lut_sigmoid);
endtask

function automatic int sat_q88(input longint x);
	if (x > Q_MAX)		return Q_MAX;
	else if (x < Q_MIN)	return Q_MIN;
	else			return int'(x);
endfunction

// x is guaranteed to be within [Q_MIN, Q_MAX] (vector unit saturates)
function automatic int ref_activation(input logic [1:0] fn, input int x);
	logic [7:0]	idx, frac, idx_next;
	int		lut_val, lut_next, corr;

	case (fn)
		2'b00: return (x < 0) ? 0 : x;			// RELU
		2'b01, 2'b10: begin				// GELU / SIGMOID
			idx	= x[15:8];
			frac	= x[7:0];
			// clamp at x = +127 (0x7F); 0xFF wraps naturally to 0x00
			idx_next = (idx == 8'h7F) ? 8'h7F : (idx + 8'd1);
			lut_val  = (fn == 2'b01) ? int'(lut_gelu[idx])
			                         : int'(lut_sigmoid[idx]);
			lut_next = (fn == 2'b01) ? int'(lut_gelu[idx_next])
			                         : int'(lut_sigmoid[idx_next]);
			corr = lut_val + (((lut_next - lut_val) * int'(frac)) >>> 8);
			return sat_q88(longint'(corr));
		end
		default: return x;				// passthrough
	endcase
endfunction

function automatic int ref_lane(input logic [1:0] vec_op,
                                input logic [1:0] act_fn,
                                input longint mac,
                                input int bias_v,
                                input int scale_v);
	longint	v;
	int	vec_res;
	case (vec_op)
		2'b00:	 v = longint'(bias_v) + mac;			// ADD
		2'b01:	 v = (longint'(bias_v) * mac) >>> 8;		// MUL
		2'b10:	 v = (longint'(bias_v) * scale_v) >>> 8;	// SCALE
		default: v = longint'(bias_v);
	endcase
	vec_res = (vec_op inside {2'b00, 2'b01, 2'b10}) ? sat_q88(v) : int'(v);
	return ref_activation(act_fn, vec_res);
endfunction

function automatic string vec_op_name(input logic [1:0] op);
	case (op)
		2'b00:	 return "ADD";
		2'b01:	 return "MUL";
		2'b10:	 return "SCALE";
		default: return "PASSTHROUGH";
	endcase
endfunction

function automatic string act_fn_name(input logic [1:0] fn);
	case (fn)
		2'b00:	 return "RELU";
		2'b01:	 return "GELU";
		2'b10:	 return "SIGMOID";
		default: return "PASSTHROUGH";
	endcase
endfunction

endpackage
