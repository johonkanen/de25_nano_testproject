# quartus_sh -t make_project.tcl <build dir> [seed] [filler] [line_a.qdb]
lassign $quartus(args) dir seed filler qdb
if {$seed eq ""} {set seed 1}; if {$filler eq ""} {set filler 0}
set here [file dirname [file normalize [info script]]]
file mkdir $dir; cd $dir
project_new trial -overwrite
set g {set_global_assignment -name}
foreach {n v} [list FAMILY "Agilex 5" DEVICE A5EB013BB23BE4SCS TOP_LEVEL_ENTITY trial_top VHDL_INPUT_VERSION VHDL_2019 \
    PROJECT_OUTPUT_DIRECTORY output_files SEED $seed NUM_PARALLEL_PROCESSORS 8 ALLOW_REGISTER_RETIMING OFF] {
    set_global_assignment -name $n $v }
set_global_assignment -name VHDL_FILE $here/../carry_line.vhd
set_global_assignment -name VHDL_FILE $here/trial_top.vhd
set_global_assignment -name SDC_FILE $here/trial.sdc
set_parameter -name g_filler $filler
foreach {p s} {PIN_V16 fast_clock PIN_BF23 sample_clock PIN_H16 serial_in PIN_Y1 load PIN_C2 lead PIN_P1 hold
               PIN_F2 reference PIN_L1 line_a PIN_U2 line_b PIN_Y2 observe} {
    set_location_assignment $p -to $s
    set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to $s }
foreach l {a b} { set_instance_assignment -name PARTITION line_$l -to u_line_$l }
if {$qdb ne ""} { set_instance_assignment -name QDB_FILE_PARTITION $qdb -to u_line_a }
if {[file exists $here/regions.tcl]} { source $here/regions.tcl }
project_close
