# =============================================================================
# Vivado Synthesis + Fixed-Frequency P&R (100 MHz, 200 MHz)
#
# Usage (called by run.sh / run_one.sh):
#   vivado -mode batch -source synth_fix_freq.tcl \
#       -tclargs <vlog_dir> <modules_file> <results_dir> <logs_dir>
#
# For each module in <modules_file>:
#   1. Read all Verilog from <vlog_dir>
#   2. Synthesize for the target part
#   3. Run P&R at 100 MHz and 200 MHz
#   4. Report utilization (flat + hierarchical) and timing at each stage
# =============================================================================

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
set PART "xcvu47p-fsvh2892-2-e"

# Fixed frequencies (MHz) and corresponding periods (ns)
set FREQ_LIST  {100}
set PERIOD_LIST {10.0}

# ---------------------------------------------------------------------------
# Parse arguments
# ---------------------------------------------------------------------------
if {$argc < 4} {
    error "Usage: vivado -mode batch -source synth_fix_freq.tcl -tclargs <vlog_dir> <modules_file> <results_dir> <logs_dir>"
}

set VLOG_DIR    [lindex $argv 0]
set MOD_FILE    [lindex $argv 1]
set RESULTS_DIR [lindex $argv 2]
set LOGS_DIR    [lindex $argv 3]

file mkdir $RESULTS_DIR
file mkdir $LOGS_DIR

# ---------------------------------------------------------------------------
# Read module list
# ---------------------------------------------------------------------------
set fp [open $MOD_FILE r]
set mod_data [read $fp]
close $fp

set modules [list]
foreach line [split $mod_data "\n"] {
    set line [string trim $line]
    if {$line ne ""} {
        lappend modules $line
    }
}

puts "========================================================"
puts "Vivado Fixed-Frequency Area Analysis"
puts "  Part:        $PART"
puts "  Frequencies: $FREQ_LIST MHz"
puts "  Verilog dir: $VLOG_DIR"
puts "  Modules:     [llength $modules]"
puts "========================================================"

# ---------------------------------------------------------------------------
# Collect all Verilog file paths (module RTL + BSC library primitives)
# ---------------------------------------------------------------------------
set all_vlog_files [glob -nocomplain -directory $VLOG_DIR *.v]
if {[llength $all_vlog_files] == 0} {
    error "No .v files found in $VLOG_DIR"
}
puts "Found [llength $all_vlog_files] Verilog files in $VLOG_DIR"

# BSC primitives are pre-collected into $VLOG_DIR/bsc_prims by collect_bsc_prims.py
set bsc_prim_dir "$VLOG_DIR/bsc_prims"
set bsc_files [glob -nocomplain -directory $bsc_prim_dir *.v]
puts "Found [llength $bsc_files] BSC primitive files in $bsc_prim_dir"
foreach f $bsc_files {
    lappend all_vlog_files $f
}

# ---------------------------------------------------------------------------
# Process each module
# ---------------------------------------------------------------------------
foreach mod $modules {
    puts ""
    puts "========================================================"
    puts "Module: $mod"
    puts "========================================================"

    # Create per-module output directories
    set mod_results "$RESULTS_DIR/$mod"
    set mod_logs    "$LOGS_DIR/$mod"
    file mkdir $mod_results
    file mkdir $mod_logs

    # -------------------------------------------------------------------
    # Step 1: Read all Verilog sources, patch RAM style where needed
    # -------------------------------------------------------------------
    set patched_vlog_files {}

    foreach f $all_vlog_files {
	set in_fd [open $f r]
	set data [read $in_fd]
	close $in_fd

	# Add RAM_STYLE before generated arrays named arr
	regsub -all {(reg\s+\[[^]]+\]\s+arr\s*\[[^]]+\]\s*;)} $data {(* ram_style = "distributed" *) \1} data

        set patched_f "$mod_logs/[file tail $f].patched.v"
        set out_fd [open $patched_f w]
        puts $out_fd $data
        close $out_fd

        lappend patched_vlog_files $patched_f
    }

    foreach f $patched_vlog_files {
        read_verilog $f
    }

    # Force ec_B to use distributed RAM (LUTRAM) instead of FFs
    set xdc_file "$mod_logs/ram_style.xdc"
    set xdc_fd [open $xdc_file w]
    puts $xdc_fd {set_property ram_style distributed [get_cells -hierarchical -filter {NAME =~ *ec_B*arr*}]}
    close $xdc_fd
    read_xdc $xdc_file

    # -------------------------------------------------------------------
    # Step 2: Synthesize
    # -------------------------------------------------------------------
    puts "Synthesizing $mod for $PART ..."
    if {[catch {synth_design -top $mod -part $PART} synth_err]} {
        puts "ERROR: Synthesis failed for $mod: $synth_err"
        catch {close_design}
        catch {close_project}
        continue
    }
    puts "Synthesis completed for $mod"

    # Post-synthesis utilization (flat)
    report_utilization -file "$mod_results/util_synth.txt"

    # Post-synthesis utilization (hierarchical)
    report_utilization -hierarchical -file "$mod_results/util_synth_hier.txt"

    # Read post-synth LUT/Slice counts
    set synth_luts "N/A"
    set synth_slices "N/A"
    if {![catch {set f [open "$mod_results/util_synth.txt" r]}]} {
        set udata [read $f]
        close $f
        if {[regexp {CLB LUTs\s+\|\s+(\d+)} $udata -> val]} {
            set synth_luts $val
        }
        if {[regexp {SLICE\s+\|\s+(\d+)} $udata -> val]} {
            set synth_slices $val
        }
    }
    puts "Post-synthesis: LUTs=$synth_luts  Slices=$synth_slices"

    # Save post-synthesis checkpoint
    set synth_dcp "$mod_results/post_synth.dcp"
    write_checkpoint -force $synth_dcp
    close_design

    # -------------------------------------------------------------------
    # Step 3: Fixed-frequency P&R
    # -------------------------------------------------------------------
    for {set idx 0} {$idx < [llength $FREQ_LIST]} {incr idx} {
        set freq [lindex $FREQ_LIST $idx]
        set period [lindex $PERIOD_LIST $idx]

        puts ""
        puts "--- P&R at ${freq} MHz (period=${period} ns) ---"

        # Open fresh post-synthesis checkpoint
        open_checkpoint $synth_dcp

        # Apply clock constraint
        if {[catch {create_clock -name CLK -period $period [get_ports CLK]} clk_err]} {
            puts "WARNING: create_clock failed: $clk_err"
            puts "  (Module may be purely combinational or have a non-standard clock port)"
            close_design
            continue
        }

        # Place and route
        set pnr_ok 1
        if {[catch {
            opt_design -retarget -propconst -sweep
            place_design -directive Explore
            route_design -directive Explore
        } pnr_err]} {
            puts "WARNING: P&R failed at ${freq} MHz: $pnr_err"
            set pnr_ok 0
        }

        if {$pnr_ok} {
            # Utilization reports (flat + hierarchical)
            report_utilization -file "$mod_results/util_impl_${freq}mhz.txt"
            report_utilization -hierarchical -file "$mod_results/util_impl_hier_${freq}mhz.txt"

            # Timing report
            report_timing_summary -delay_type min_max -path_type full_clock_expanded \
                -report_unconstrained -check_timing_verbose \
                -max_paths 3 -nworst 3 -significant_digits 3 \
                -input_pins -file "$mod_results/timing_${freq}mhz.txt"

            # Parse WNS
            set wns -999
            if {![catch {set f [open "$mod_results/timing_${freq}mhz.txt" r]}]} {
                set tdata [read $f]
                close $f
                if {[regexp {WNS\(ns\)\s+TNS\(ns\).*?\n\s*(-?\d+\.?\d*)} $tdata -> val]} {
                    set wns $val
                }
            }

            # Parse LUT and Slice counts
            set impl_luts 0
            set impl_slices 0
            if {![catch {set f [open "$mod_results/util_impl_${freq}mhz.txt" r]}]} {
                set udata [read $f]
                close $f
                if {[regexp {CLB LUTs\s+\|\s+(\d+)} $udata -> val]} {
                    set impl_luts $val
                }
                if {[regexp {SLICE\s+\|\s+(\d+)} $udata -> val]} {
                    set impl_slices $val
                }
            }

            if {$wns >= 0} {
                set timing_status "met"
            } else {
                set timing_status "not_met"
            }

            puts "  WNS = $wns ns | LUTs = $impl_luts | Slices = $impl_slices | Timing: $timing_status"
        }

        close_design
    }

    puts ""
    puts "Reports written to: $mod_results/"

    # Clean up checkpoint to save disk space
    catch {file delete $synth_dcp}
}

puts ""
puts "========================================================"
puts "All modules processed."
puts "Results in: $RESULTS_DIR/"
puts "========================================================"

quit
