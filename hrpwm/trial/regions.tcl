# The two lines side by side, near HVIO bank 6D (L1 is at X107 Y53). A carry chain does not go above
# row 48 here (seen in the trial: the fitter refuses a chain that would have to), and runs downwards.
foreach {l region} {a "X99 Y20 X106 Y48" b "X89 Y20 X96 Y48"} {
    set_instance_assignment -name PLACE_REGION $region -to u_line_$l
    set_instance_assignment -name RESERVE_PLACE_REGION ON -to u_line_$l
    set_instance_assignment -name CORE_ONLY_PLACE_REGION ON -to u_line_$l
}
