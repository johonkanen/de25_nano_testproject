create_clock -name fast_clock   -period 1.667 [get_ports fast_clock]
create_clock -name sample_clock -period 20.0  [get_ports sample_clock]
derive_clock_uncertainty
set_clock_groups -asynchronous -group {fast_clock} -group {sample_clock}
set_false_path -from [get_ports {serial_in load lead hold}]
set_false_path -to   [get_ports {observe reference line_a line_b}]
