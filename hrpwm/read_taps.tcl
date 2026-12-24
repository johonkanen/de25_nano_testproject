# quartus_sta -t read_taps.tcl <project> <revision> <out.csv> <line instance> <pin> ...
# Every tap's delay in the timing model for each operating condition, ps, one row a tap and edge:
#   entry  launch register's clock to the first carry out     chain  on to the last bit's sum
#   exit   from there to the pin     clock  the clock's arrival at the launch register
package require ::quartus::project
package require ::quartus::sta
lassign $quartus(args) project revision out
set lines [lrange $quartus(args) 3 end]
project_open $project -revision $revision
create_timing_netlist -snapshot final
read_sdc
set f [open $out w]
puts $f "corner,line,tap,edge,clock,entry,chain,exit,location"
foreach_in_collection oc [get_available_operating_conditions] {
    set_operating_conditions $oc
    update_timing_netlist
    set corner [string map {" " _} [get_operating_conditions_info $oc -display_name]]
    foreach {inst pin} $lines {
        array unset worst
        foreach {from to edge} {-rise_from -rise_to r -fall_from -fall_to f} {
        foreach_in_collection p [get_path $from [get_registers "$inst|launch*"] $to [get_ports $pin] -npaths 20000 -nworst 20000] {
            set entry 0.0; set chain 0.0; set exit 0.0; set state entry; set tap -1; set loc ?
            foreach_in_collection pt [get_path_info $p -arrival_points] {
                set nd [get_point_info $pt -node]; if {$nd eq ""} continue
                set n [get_node_info $nd -name]
                if {$tap < 0 && [regexp {launch\[(\d+)\]} $n -> tap]} {set loc [get_point_info $pt -location]}
                set $state [expr {[set $state] + 1000.0 * [get_point_info $pt -incremental_delay]}]
                if {[string match "*|cout" $n] && $state eq "entry"} {set state chain}
                if {[string match "*|sumout" $n]} {set state exit}
            }
            set total [expr {$entry + $chain + $exit}]
            set key "$tap,$edge"
            if {![info exists worst($key)] || $total > [lindex $worst($key) 0]} {
                set worst($key) [list $total $entry $chain $exit $loc] }
        } }
        array unset arrival
        foreach_in_collection p [get_timing_paths -setup -to [get_registers "$inst|launch*"] -npaths 2000 -nworst 1] {
            regexp {launch\[(\d+)\]} [get_node_info [get_path_info $p -to] -name] -> t
            set c 0.0
            foreach_in_collection pt [get_path_info $p -required_points] {
                if {[get_point_info $pt -type] eq "clknet"} {set c [expr {$c + 1000.0 * [get_point_info $pt -incremental_delay]}]} }
            set arrival($t) $c }
        foreach key [lsort -dictionary [array names worst]] {
            lassign $worst($key) total entry chain exit loc
            set t [lindex [split $key ,] 0]
            set c [expr {[info exists arrival($t)] ? $arrival($t) : -1}]
            puts $f [format "%s,%s,%s,%.1f,%.1f,%.1f,%.1f,%s" $corner $inst $key $c $entry $chain $exit $loc]
        }
    }
}
close $f
project_close
