package require -exact ttrek-web-address-book::manifest 0.3.1
package require ttrek-web-user 3.0.0
package require ttrek-web-components 0.1.13
package require ttrek-web-i18n
package require ksuid

namespace eval ::ttrek::web::address_book {
    variable root [file dirname [file dirname [file normalize [info script]]]]
    variable lengths {name 128 organization 128 line1 160 line2 480 city 100 state 100 postal_code 20 country 2 phone 40 label 80}
}

proc ::ttrek::web::address_book::initdb {db} {
    variable root
    ::tpersist::db_apply_schema $db [file join $root sql schema.json] -additive true
}

# These package-owned snapshots are the pinned platform reference packs.
proc ::ttrek::web::address_book::reference {dataset} {
    variable root
    variable references
    if {![dict exists $references $dataset]} {
        set values {}
        set file [open [file join $root data $dataset.jsonl]]
        try {
            fconfigure $file -encoding utf-8
            gets $file
            while {[gets $file line] >= 0} {
                set record [::tjson::json_to_simple $line]
                if {[dict exists $record complete]} break
                set row [dict get $record values]
                if {$dataset eq "countries"} {
                    dict set values [dict get $row country_code] [dict get $row name]
                } else {
                    dict set values [dict get $row calling_code] 1
                }
            }
        } finally {close $file}
        dict set references $dataset $values
    }
    return [dict get $references $dataset]
}
namespace eval ::ttrek::web::address_book {variable references {}}

proc ::ttrek::web::address_book::normalize {fields {enabled phone}} {
    variable lengths
    foreach field {organization line2 phone} {
        if {$field ni $enabled} {dict unset fields $field}
    }
    dict for {key limit} $lengths {
        set raw [dict getdef $fields $key {}]
        set checked $raw
        if {$key eq "line2"} {
            set raw [string map [list "\r\n" "\n"] $raw]
            if {[llength [split $raw "\n"]] > 3} {throw {TTREK DATA 422} "Use up to three additional address lines."}
            set checked [string map [list "\n" ""] $raw]
        }
        if {[regexp {[[:cntrl:]]} $checked] || [string length $raw] > $limit} {
            throw {TTREK DATA 422} "Invalid address field: $key."
        }
        dict set entry $key [string trim $raw]
    }
    foreach field {name line1} {
        if {[dict get $entry $field] eq {}} {throw {TTREK DATA 422} "Enter the recipient and street address."}
    }
    set country [string toupper [dict get $entry country]]
    if {![dict exists [reference countries] $country]} {throw {TTREK DATA 422} "Choose a country from the list."}
    dict set entry country $country
    if {"phone" ni $enabled} {return $entry}
    set phone [string map {" " "" "-" "" "(" "" ")" "" "." ""} [dict get $entry phone]]
    if {![regexp {^\+([1-9][0-9]{1,14})$} $phone -> digits]} {
        throw {TTREK DATA 422} "Enter a phone number beginning with + and its calling code."
    }
    set codes [reference calling_codes]
    for {set length 1} {$length <= 3 && $length < [string length $digits]} {incr length} {
        if {[dict exists $codes [string range $digits 0 $length-1]]} {
            dict set entry phone $phone
            return $entry
        }
    }
    throw {TTREK DATA 422} "Enter a recognized calling code followed by the phone number."
}

proc ::ttrek::web::address_book::display {entry} {
    set lines {}
    foreach field {name organization line1 line2} {
        if {[dict getdef $entry $field {}] ne {}} {lappend lines [dict get $entry $field]}
    }
    set locality {}
    foreach field {city state postal_code} {
        if {[dict getdef $entry $field {}] ne {}} {lappend locality [dict get $entry $field]}
    }
    if {[llength $locality]} {lappend lines [join $locality " "]}
    lappend lines [dict get $entry country]
    if {[dict getdef $entry phone {}] ne {}} {lappend lines [dict get $entry phone]}
    join $lines "\n"
}

source [file join $::ttrek::web::address_book::root library storage.tcl]

# Native management and app handlers share the same confirmation and mutation paths.
proc ::ttrek::web::address_book::prepare_removal {store uid id revision} {
    set entry [get_address $store $uid $id]
    if {[dict get $entry revision] ne $revision} {conflict}
    dict set entry confirmation [::ttrek::web::user::tag $store [list $uid $id $revision] address-book-remove]
    return $entry
}

proc ::ttrek::web::address_book::member {mount request context writable operation uid args} {
    set store [dict get $mount -store]
    set enabled [dict get $mount -fields]
    if {$operation in {remember create_address update_address prepare_removal delete_address set_default}} {
        if {!$writable || [dict get $request method] ne "POST" ||
            ![::ttrek::web::user::csrf [dict get $mount -user] verify $request $context [lindex $args end]]} {
            throw {TTREK DATA 403} "Invalid form token."
        }
        set args [lrange $args 0 end-1]
    }
    switch -- $operation {
        normalize {return [normalize [lindex $args 0] $enabled]}
        picker {
            lassign $args purpose fields
            return [picker [dict get $mount -prefix] $purpose [list_addresses $store $uid $purpose] $fields $context $enabled]
        }
        remember {
            create_address $store $uid [lindex $args 0] shipping $enabled
            return {}
        }
        list - list_addresses {return [list_addresses $store $uid {*}$args]}
        get_address {return [get_address $store $uid {*}$args]}
        get_default {return [get_default $store $uid {*}$args]}
        create_address {return [create_address $store $uid {*}$args $enabled]}
        update_address {return [update_address $store $uid {*}$args $enabled]}
        prepare_removal {return [prepare_removal $store $uid {*}$args]}
        delete_address {return [delete_address $store $uid {*}$args]}
        set_default {return [set_default $store $uid {*}$args]}
        resolve {
            set entry [resolve $store $uid {*}$args]
            if {"phone" in $enabled && [dict getdef $entry phone {}] eq {}} {
                throw {TTREK DATA 409} "Add a contact phone to the saved address before using it."
            }
            return $entry
        }
    }
    throw {TTREK DATA 422} "Unknown address book operation."
}

proc ::ttrek::web::address_book::safe_interp_address_book_sample {prefix writable operation uid args} {
    switch -- $operation {
        normalize {return [normalize [lindex $args 0]]}
        list - list_addresses - get_default {return {}}
        get_address - prepare_removal {throw {TTREK DATA 404} "Address unavailable."}
        picker {return [picker $prefix [lindex $args 0] {} [lindex $args 1]]}
        resolve {throw {TTREK DATA 409} "The selected address changed. Review your addresses again."}
        remember - create_address - update_address - delete_address - set_default {
            if {!$writable} {throw {TTREK DATA 403} "This preview is read-only."}
            if {$operation in {create_address update_address}} {
                set entry [normalize [lindex $args end-2]]
                set id [expr {$operation eq "create_address" ? "sample" : [lindex $args 0]}]
                return [dict merge $entry [dict create id $id revision sample version sample selection $id.sample \
                    roles [lindex $args end-1] default_shipping 0 default_billing 0 display [display $entry]]]
            }
            return {}
        }
    }
}

# Send only the configured billing fields to the browser. Card details stay with Stripe.
proc ::ttrek::web::address_book::billing_choices {store uid fields} {
    set choices {}
    foreach entry [list_addresses $store $uid billing] {
        set values [dict filter $entry key {*}$fields]
        if {![dict size $values]} continue
        set label [dict get $entry label]
        if {$label eq {}} {set label [dict get $entry line1]}
        lappend choices [strings [dict create label $label selected [expr {[dict get $entry default_billing] ? "yes" : ""}] \
            values [::tjson::typed_to_json [strings $values]]]]
    }
    return [list L $choices]
}

# The host fixes the service and authenticated identity when creating this alias.
proc ::ttrek::web::address_book::safe_interp_address_book {prefix uid services operation args} {
    if {$uid eq {}} {throw {TTREK DATA 401} "Sign in to use your address book."}
    set service [dict get $services default]
    switch -- $operation {
        url {if {![llength $args]} {return $prefix}}
        list - list_addresses {
            if {$operation eq "list_addresses" && ![llength $args]} {set args all}
            if {[llength $args] == 1 && [lindex $args 0] in {shipping billing all}} {
                return [{*}$service $operation $uid {*}$args]
            }
        }
        get_address - get_default - create_address - update_address - prepare_removal - delete_address - set_default {
            set counts {get_address 1 get_default 1 create_address 3 update_address 5 prepare_removal 3 delete_address 4 set_default 4}
            if {[llength $args] == [dict get $counts $operation]} {
                if {$operation in {set_default get_default}} {check_role [lindex $args 0]}
                if {$operation in {create_address update_address}} {
                    if {[catch {dict size [lindex $args end-2]}] || [catch {llength [lindex $args end-1]}]} {
                        throw {TTREK DATA 422} "Invalid address fields or roles."
                    }
                }
                return [{*}$service $operation $uid {*}$args]
            }
        }
        resolve {
            if {[llength $args] == 2 && [lindex $args 0] in {shipping billing all}} {
                return [{*}$service resolve $uid {*}$args]
            }
        }
        remember {if {[llength $args] == 2} {return [{*}$service remember $uid {*}$args]}}
        normalize {if {[llength $args] == 1} {return [{*}$service normalize $uid {*}$args]}}
        format {if {[llength $args] == 1} {return [display [lindex $args 0]]}}
        picker {
            if {[llength $args] in {0 1 2}} {
                set purpose [expr {[llength $args] ? [lindex $args 0] : "all"}]
                if {$purpose ni {shipping billing all}} {throw {TTREK DATA 422} "Choose a valid address purpose."}
                return [{*}$service picker $uid $purpose [lindex $args 1]]
            }
        }
    }
    throw {TTREK DATA 422} "Unknown address book operation or arguments."
}

source [file join $::ttrek::web::address_book::root library http.tcl]
package provide ttrek-web-address-book 0.3.1
package provide ttrek-web-address-book::handler 1.0
