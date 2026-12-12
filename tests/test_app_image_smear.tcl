# ======================================================================
# Chesswiz App Test - native diagonal photo overlays
# ======================================================================
# The board piece renderer builds diffuse shadows by repeatedly overlaying
# shrinking copies of a mask along the diagonal.  The native smear primitive
# must be pixel-identical to that Tk sequence; this is not a perceptual or
# approximate-rendering test.
# ======================================================================
package require Tcl 8.5
package require tcltest 2.5

namespace eval ::scidb::test::image_smear {

proc fillPhoto {photo size seed} {
	for {set y 0} {$y < $size} {incr y} {
		for {set x 0} {$x < $size} {incr x} {
			set n [expr {($x*73 + $y*151 + $seed*199) & 255}]
			set r [expr {($n*3 + 17) & 255}]
			set g [expr {($n*5 + 31) & 255}]
			set b [expr {($n*7 + 47) & 255}]
			$photo put [format {#%02x%02x%02x} $r $g $b] -to $x $y
			set alpha [expr {(($n*11 + $x*19 + $y*23) & 255)/255.0}]
			::scidb::tk::image alpha $alpha $photo -composite set \
				-area $x $y [expr {$x + 1}] [expr {$y + 1}]
		}
	}
}

proc reference {src dst steps} {
	set size [image width $src]
	set s [expr {$size - 1}]
	set offset 1
	for {set i 0} {$i < $steps} {incr i} {
		$dst copy $src \
			-from 0 0 $s $s \
			-to $offset $offset $size $size \
			-compositingrule overlay
		incr s -1
		incr offset
	}
}

proc pixels {photo} {
	return [$photo data -format png]
}

tcltest::test image-smear-equivalence {native diagonal overlays match the original Tk pixel sequence} -body {
	set results {}
	foreach size {1 2 7 19 64} {
		foreach steps {0 1 2 3 5 25} {
			set effectiveSteps [expr {min($steps, $size)}]
			set src [image create photo -width $size -height $size]
			set initial [image create photo -width $size -height $size]
			set expected [image create photo -width $size -height $size]
			set actual [image create photo -width $size -height $size]
			fillPhoto $src $size [expr {$size + $steps}]
			fillPhoto $initial $size [expr {$size*3 + $steps + 1}]
			$expected copy $initial
			$actual copy $initial
			reference $src $expected $effectiveSteps
			::scidb::tk::image smear $effectiveSteps $src $actual
			lappend results [list $size $steps [expr {[pixels $expected] eq [pixels $actual]}]]
			image delete $src $initial $expected $actual
		}
	}
	set failures [lsearch -all -inline -index 2 -exact $results 0]
	if {[llength $failures]} { return [list mismatch $failures] }
	return [llength $results]
} -result 30

tcltest::test image-smear-empty {empty images and zero steps are safe no-ops} -body {
	set src [image create photo]
	set dst [image create photo]
	set before [pixels $dst]
	set result [list [::scidb::tk::image smear 0 $src $dst] \
		[::scidb::tk::image smear 4 $src $dst] \
		[expr {[pixels $dst] eq $before}]]
	image delete $src $dst
	return $result
} -result {{} {} 1}

tcltest::test image-smear-validation {invalid counts, extra args, and mismatched images are rejected} -body {
	set src [image create photo -width 3 -height 3]
	set dst [image create photo -width 4 -height 4]
	set results {}
	foreach steps {-1 nope} {
		lappend results [catch {::scidb::tk::image smear $steps $src $dst}]
	}
	lappend results [catch {::scidb::tk::image smear 2 $src $dst}]
	lappend results [catch {::scidb::tk::image smear 1 $src $src extra_arg}]
	image delete $src $dst
	return $results
} -result {1 1 1 1}

tcltest::cleanupTests

} ;# namespace ::scidb::test::image_smear
