set TECH_LEF [_env TECH_LEF $SCL_DIR/techlef/${SCL}__nom.tlef]
set CELL_LEF [_env CELL_LEF $SCL_DIR/lef/$SCL.lef]
set CELL_GDS [_env CELL_GDS $SCL_DIR/gds/$SCL.gds]
set CELL_SPICE [_env CELL_SPICE $SCL_DIR/spice/$SCL.spice]
set CELL_VERILOG [_env CELL_VERILOG $SCL_DIR/verilog/$SCL.v]

array set CORNER_VDD {
    tt 1.80
    ss 1.60
    ff 1.95
}

set RC_CORNERS {min max nom}
foreach r $RC_CORNERS {
    set RCX_RULES($r) $TECH_DIR/openlane/rules.openrcx.$PDK.$r.calibre
}

set TAP_CELL       "${SCL}__tapvpwrvgnd_1"
set ENDCAP_CELL    "${SCL}__decap_3"
set TAPCELL_DIST   13                      
set DIODE_CELL     "${SCL}__diode_2"
set CTS_ROOT_BUF   "${SCL}__clkbuf_16"
set CTS_BUFS       [list ${SCL}__clkbuf_8 ${SCL}__clkbuf_4 ${SCL}__clkbuf_2]
set HOLD_BUF_CELL  "${SCL}__dlygate4sd3_1"
set DECAP_CELLS    [list ${SCL}__decap_12 ${SCL}__decap_8 ${SCL}__decap_6 \
                         ${SCL}__decap_4 ${SCL}__decap_3]
set FILL_CELLS     [list ${SCL}__fill_2 ${SCL}__fill_1]