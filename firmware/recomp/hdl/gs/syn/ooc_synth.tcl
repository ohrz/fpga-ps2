#-----------------------------------------------------------------------------
# Title      : Out-of-context synthesis and implementation of one GS HDL unit
# File       : ooc_synth.tcl
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-07
#-----------------------------------------------------------------------------
# Description:
# Synthesizes one entity of firmware/recomp/hdl/gs out of context (no I/O buffers).
# Then the script runs opt_design, place_design, phys_opt_design and route_design.
# The script reads the VHDL files of the unit as VHDL-2008: the file of the top entity and
# the files of the entities and packages that it uses (found with "work.<name>" in the text).
# The other files of the gs directory and the test benches are not read.
# In out-of-context mode, the ports have no location and their nets have no route delay.
# Thus the script writes a wrapper (ooc_wrap.vhd) into the output directory.
# The wrapper puts a register on each input and on each output of the unit (instance dut).
# Then each path of the unit starts and stops at a register, and the timing includes the routes.
# The wrapper ports have no input delay and no output delay. Thus their paths are not constrained.
# A port of a record type becomes a flat std_logic_vector in the wrapper. The script finds the
# bits of the record from the port names of the elaborated design (for example o_prim[v][0][x][3]).
# The script reads the type name of the port from the entity declaration of the top file.
# The clock is on the port clk. The script writes the reports and a short summary
# (summary.txt) into the output directory. The resource counts are for the unit only.
# dut_* are the logic cells of the netlist. util_* are the numbers of the utilization report.
# Arguments (tclargs):
#   1. top entity, for example gs_addr
#   2. output directory
#   3. clock period in ns (optional, default 4.000 = 250 MHz)
#   4. part (optional, default xczu7ev-ffvc1156-2-e of the ZCU106)
#   5. VHDL files, separated by commas (optional, default: found from the top entity).
#      A relative path starts in the gs directory.
# Environment (optional):
#   OOC_GENERICS  generics of the unit, separated by commas, for example COMPACT=true,SIDE_W=35.
#                 The wrapper gives all of them to the instance dut. The first elaboration
#                 gets only the integer values, because they can change the port widths.
# Example:
#   vivado -mode batch -source ooc_synth.tcl -tclargs gs_addr <dir> 4.000
# The results are synthesis and implementation results. They are not hardware results.
#-----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
#-----------------------------------------------------------------------------

if {[llength $argv] < 2} {
    puts "ERROR: arguments: <top> <output directory> \[period_ns\] \[part\] \[files\]"
    exit 1
}
set top     [lindex $argv 0]
set out_dir [file normalize [lindex $argv 1]]
set period  [expr {[llength $argv] > 2 ? [lindex $argv 2] : 4.000}]
set part    [expr {[llength $argv] > 3 ? [lindex $argv 3] : "xczu7ev-ffvc1156-2-e"}]

# Generics of the unit from the environment: a list of name and value
set generics {}
if {[info exists ::env(OOC_GENERICS)] && $::env(OOC_GENERICS) ne ""} {
    foreach g [split $::env(OOC_GENERICS) ","] {
        if {![regexp {^(\w+)=(\S+)$} $g all gname gvalue]} {
            puts "ERROR: generic $g is not <name>=<value>"
            exit 1
        }
        lappend generics $gname $gvalue
    }
}
set rtl_generics {}
foreach {gname gvalue} $generics {
    if {[string is integer -strict $gvalue]} {
        lappend rtl_generics -generic "$gname=$gvalue"
    }
}

# A different job can use the PC at the same time. Use a maximum of 4 threads.
set_param general.maxThreads 4

set hdl_dir [file normalize [file join [file dirname [info script]] ..]]
file mkdir $out_dir

# Source files: from the argument, or the file of the top entity with the files that it uses.
proc read_text {file} {
    set fh [open $file r]
    set text [read $fh]
    close $fh
    # remove the comments
    return [regsub -all {\-\-[^\n]*} $text ""]
}
# Depth first: the files that a file uses go before the file. owner maps a name to a file.
proc visit_file {f owner order_var visit_var} {
    upvar $order_var order
    upvar $visit_var visit
    if {[dict exists $visit $f]} {
        return
    }
    dict set visit $f 1
    foreach {all name} [regexp -all -inline -nocase {\ywork\.(\w+)} [read_text $f]] {
        set name [string tolower $name]
        if {[dict exists $owner $name]} {
            visit_file [dict get $owner $name] $owner order visit
        }
    }
    lappend order $f
}
proc find_sources {hdl_dir top} {
    set owner {}
    foreach f [lsort [glob -directory $hdl_dir *.vhd]] {
        foreach {all kind name} [regexp -all -inline -nocase {(?:^|\n)\s*(entity|package)\s+(\w+)\s+is\y} [read_text $f]] {
            dict set owner [string tolower $name] $f
        }
    }
    if {![dict exists $owner $top]} {
        puts "ERROR: no entity $top in $hdl_dir"
        exit 1
    }
    set order {}
    set visit {}
    visit_file [dict get $owner $top] $owner order visit
    return $order
}
if {[llength $argv] > 4} {
    set sources {}
    foreach f [split [lindex $argv 4] ","] {
        lappend sources [file normalize [file join $hdl_dir $f]]
    }
} else {
    set sources [find_sources $hdl_dir $top]
}
puts "OOC sources: $sources"
read_vhdl -vhdl2008 $sources

# The packages of the sources (use clause in the wrapper, for the types of record ports)
set packages {}
foreach f $sources {
    foreach {all name} [regexp -all -inline -nocase {(?:^|\n)\s*package\s+(\w+)\s+is\y} [read_text $f]] {
        lappend packages $name
    }
}
# The text of the entity declaration of the top entity (for the types of the record ports)
set top_text ""
foreach f $sources {
    set text [read_text $f]
    if {[regexp -nocase "(?:^|\\n)\\s*entity\\s+$top\\s+is\\y" $text]} {
        append top_text $text
    }
}

# 1. Elaborate the unit and get its ports. A port is std_logic, std_logic_vector, or a record.
# A bit of a record port has a name with words in brackets, for example o_prim[v][0][x][3].
synth_design -rtl -top $top -part $part -mode out_of_context {*}$rtl_generics
set ports {}
set recs {}
foreach p [get_ports] {
    set pname [get_property NAME $p]
    set dir [string tolower [get_property DIRECTION $p]]
    if {[regexp {\[[A-Za-z_]} $pname]} {
        set base [lindex [split $pname "\["] 0]
        if {![regexp -nocase "\\m$base\\s*:\\s*(?:in|out|inout|buffer)\\s+(\[A-Za-z0-9_.\]+)" $top_text all type]} {
            puts "ERROR: no type of the record port $base in the entity $top"
            exit 1
        }
        if {![dict exists $recs $base]} {
            dict set recs $base [list $dir $type {}]
        }
        lassign [dict get $recs $base] d t bits
        lappend bits $pname
        dict set recs $base [list $d $t $bits]
        continue
    }
    set bus [get_property BUS_NAME $p]
    set name [expr {$bus eq "" ? $pname : $bus}]
    if {[dict exists $ports $name]} {
        continue
    }
    if {$bus eq ""} {
        set type "std_logic"
    } else {
        set hi [get_property BUS_START $p]
        set lo [get_property BUS_STOP $p]
        set bdir [expr {$hi >= $lo ? "downto" : "to"}]
        set type "std_logic_vector($hi $bdir $lo)"
        # A port of type unsigned or signed keeps this type (the netlist has only bit names).
        if {[regexp -nocase "\\m$name\\s*:\\s*(?:in|out|inout|buffer)\\s+(unsigned|signed)\\M" $top_text all utype]} {
            set type "[string tolower $utype]($hi $bdir $lo)"
        }
        # A port of an integer type is a register of this type in the wrapper (without its range).
        if {[regexp -nocase "\\m$name\\M\[^:;\]*:\\s*(?:in|out|inout|buffer)\\s+(natural|integer|positive)\\M" $top_text all itype]} {
            set type [string tolower $itype]
        }
    }
    dict set ports $name [list $dir $type]
}
close_design
if {![dict exists $ports clk]} {
    puts "ERROR: $top has no port clk"
    exit 1
}

# A VHDL name from a bit name: o_prim[v][0][x][3] -> o_prim.v(0).x(3)
proc vhdl_name {pname} {
    set name [lindex [split $pname "\["] 0]
    foreach {all part} [regexp -all -inline {\[([^\]]+)\]} $pname] {
        if {[string is integer -strict $part]} {
            append name "($part)"
        } else {
            append name ".$part"
        }
    }
    return $name
}

# 2. Write the wrapper: a register on each port of the unit, except clk.
# A plain port keeps its type. A record port is a std_logic_vector in the wrapper,
# one bit for each bit of the record (list rbits, sorted, bit k is the element k of the vector).
set wrap [file join $out_dir ooc_wrap.vhd]
set fh [open $wrap w]
puts $fh "-- Generated by ooc_synth.tcl: a register on each port of $top"
puts $fh "library ieee;"
puts $fh "use ieee.std_logic_1164.all;"
puts $fh "use ieee.numeric_std.all;"
foreach pkg $packages {
    puts $fh "use work.$pkg.all;"
}
puts $fh "entity ooc_wrap is"
puts $fh "  port ("
set decl {}
dict for {name info} $ports {
    lassign $info dir type
    lappend decl "    $name : $dir $type"
}
set rbits {}
dict for {name info} $recs {
    lassign $info dir type bits
    set bits [lsort -dictionary $bits]
    dict set rbits $name $bits
    lappend decl "    $name : $dir std_logic_vector([expr {[llength $bits] - 1}] downto 0)"
}
puts $fh "[join $decl ";\n"]"
puts $fh "  );"
puts $fh "end entity ooc_wrap;"
puts $fh "architecture rtl of ooc_wrap is"
dict for {name info} $ports {
    if {$name ne "clk"} {
        puts $fh "  signal r_$name : [lindex $info 1];"
    }
}
dict for {name info} $recs {
    puts $fh "  signal r_$name : [lindex $info 1];"
}
puts $fh "begin"
puts $fh "  process (clk)"
puts $fh "  begin"
puts $fh "    if rising_edge(clk) then"
dict for {name info} $ports {
    if {$name ne "clk" && [lindex $info 0] eq "in"} {
        puts $fh "      r_$name <= $name;"
    }
}
dict for {name info} $recs {
    if {[lindex $info 0] eq "in"} {
        set k 0
        foreach bit [dict get $rbits $name] {
            puts $fh "      r_[vhdl_name $bit] <= ${name}($k);"
            incr k
        }
    }
}
puts $fh "    end if;"
puts $fh "  end process;"
set maps {}
dict for {name info} $ports {
    if {$name eq "clk"} {
        lappend maps "      clk => clk"
    } else {
        lappend maps "      $name => r_$name"
    }
}
dict for {name info} $recs {
    lappend maps "      $name => r_$name"
}
puts $fh "  dut : entity work.$top"
if {[llength $generics] > 0} {
    set gmaps {}
    foreach {gname gvalue} $generics {
        lappend gmaps "      $gname => $gvalue"
    }
    puts $fh "    generic map ("
    puts $fh "[join $gmaps ",\n"]"
    puts $fh "    )"
}
puts $fh "    port map ("
puts $fh "[join $maps ",\n"]"
puts $fh "    );"
# The outputs of the unit go through a second register to the wrapper port
puts $fh "  process (clk)"
puts $fh "  begin"
puts $fh "    if rising_edge(clk) then"
dict for {name info} $ports {
    if {[lindex $info 0] eq "out"} {
        puts $fh "      $name <= r_$name;"
    }
}
dict for {name info} $recs {
    if {[lindex $info 0] eq "out"} {
        set k 0
        foreach bit [dict get $rbits $name] {
            puts $fh "      ${name}($k) <= r_[vhdl_name $bit];"
            incr k
        }
    }
}
puts $fh "    end if;"
puts $fh "  end process;"
puts $fh "end architecture rtl;"
close $fh
set fh [open [file join $out_dir ooc_wrap.map] w]
dict for {name bits} $rbits {
    set k 0
    foreach bit $bits {
        puts $fh "${name}($k) $bit"
        incr k
    }
}
close $fh

# 3. Constraints: only the clock
set xdc [file join $out_dir ooc_clock.xdc]
set fh [open $xdc w]
puts $fh "create_clock -name clk -period $period \[get_ports clk\]"
close $fh

read_vhdl -vhdl2008 $wrap
read_xdc -mode out_of_context $xdc

# 4. Synthesis. "rebuilt" keeps the instance dut for the reports.
synth_design -top ooc_wrap -part $part -mode out_of_context -flatten_hierarchy rebuilt
# A clock source location gives an estimate of the clock delay and the clock skew
set bufg [lindex [get_sites -filter {SITE_TYPE == BUFGCE}] 0]
set_property HD.CLK_SRC $bufg [get_ports clk]
write_checkpoint -force [file join $out_dir post_synth.dcp]
report_utilization    -cells [get_cells dut] -file [file join $out_dir utilization_synth.rpt]
report_timing_summary -max_paths 10 -file [file join $out_dir timing_synth.rpt]

# 5. Implementation
opt_design
place_design
phys_opt_design
route_design
write_checkpoint -force [file join $out_dir post_route.dcp]

report_utilization    -cells [get_cells dut] -file [file join $out_dir utilization_route.rpt]
report_utilization    -hierarchical -file [file join $out_dir utilization_hier.rpt]
report_timing_summary -max_paths 10 -file [file join $out_dir timing_route.rpt]
report_design_analysis -logic_level_distribution -file [file join $out_dir logic_levels.rpt]
report_methodology    -file [file join $out_dir methodology.rpt]
report_drc            -file [file join $out_dir drc.rpt]

# 6. Short summary: worst setup path, Fmax estimate, resources of dut
set path [lindex [get_timing_paths -delay_type max -max_paths 1 -nworst 1] 0]
set wns  [get_property SLACK $path]
set whs  [get_property SLACK [lindex [get_timing_paths -delay_type min -max_paths 1 -nworst 1] 0]]
set fmax [expr {1000.0 / ($period - $wns)}]

proc cell_count {pattern} {
    return [llength [get_cells -hierarchical -quiet -filter "NAME =~ dut/* && PRIMITIVE_TYPE =~ $pattern"]]
}
set fh [open [file join $out_dir summary.txt] w]
puts $fh "top          $top"
puts $fh "sources      [join [lmap f $sources {file tail $f}] { }]"
puts $fh "part         $part"
puts $fh "generics     [expr {[llength $generics] > 0 ? $::env(OOC_GENERICS) : "default"}]"
puts $fh "period_ns    $period"
puts $fh "wns_ns       $wns"
puts $fh "whs_ns       $whs"
puts $fh [format "fmax_mhz     %.1f" $fmax]
puts $fh "path_start   [get_property STARTPOINT_PIN $path]"
puts $fh "path_end     [get_property ENDPOINT_PIN $path]"
puts $fh "logic_levels [get_property LOGIC_LEVELS $path]"
puts $fh "data_delay   [get_property DATAPATH_DELAY $path]"
puts $fh "dut_lut      [cell_count CLB.LUT.*]"
puts $fh "dut_lutram   [cell_count CLB.LUTRAM.*]"
puts $fh "dut_ff       [cell_count REGISTER.*]"
puts $fh "dut_carry8   [cell_count CLB.CARRY.*]"
puts $fh "dut_dsp      [cell_count ARITHMETIC.DSP.*]"
puts $fh "dut_bram     [cell_count BLOCKRAM.*]"
# The numbers of the utilization report of the routed unit (LUTs after the LUT combining)
set util [report_utilization -cells [get_cells dut] -return_string]
proc util_value {util label} {
    if {[regexp -line "^\\|\\s*$label\\s*\\|\\s*(\\d+)\\s*\\|" $util all value]} {
        return $value
    }
    return "n/a"
}
puts $fh "util_clb_lut   [util_value $util {CLB LUTs}]"
puts $fh "util_lut_mem   [util_value $util {LUT as Memory}]"
puts $fh "util_clb_reg   [util_value $util {CLB Registers}]"
puts $fh "util_latch     [util_value $util {Register as Latch}]"
puts $fh "util_carry8    [util_value $util {CARRY8}]"
puts $fh "util_dsp       [util_value $util {DSPs}]"
puts $fh "util_bram_tile [util_value $util {Block RAM Tile}]"
close $fh
puts [exec cat [file join $out_dir summary.txt]]

exit 0
