package ifneeded ttrek-web-address-book::manifest 0.3.1 [list apply {{dir} {
    package require ttrek-web-core 0.3.3
    ::ttrek::web::core::register ttrek-web-address-book $dir
    package provide ttrek-web-address-book::manifest 0.3.1
}} $dir]
package ifneeded ttrek-web-address-book 0.3.1 [list source [file join $dir library book.tcl]]
package ifneeded ttrek-web-address-book::handler 1.0 [list package require ttrek-web-address-book 0.3.1]
