namespace eval ::ttrek::web::address_book {
    namespace import ::tpersist::db_*
    variable encrypted {label name organization line1 line2 phone}
}

# Explicit types keep leading zeroes, Unicode and ciphertext intact across drivers.
proc ::ttrek::web::address_book::bindings {values} {
    dict map {column value} $values {
        set type text
        if {$column in {shipping billing slot}} {set type integer}
        if {$column in {created_at updated_at}} {set type bigint}
        db_value $value -type $type
    }
}

proc ::ttrek::web::address_book::owner {store uid} {
    dict create tenant [dict get $store -tenant] user_id $uid
}

# All reads, updates and deletes include the authenticated owner.
proc ::ttrek::web::address_book::scoped {store uid statement {filters {}} {alias {}}} {
    set options {}
    if {$alias ne {}} {set options [list -table $alias]}
    dict for {key value} [bindings [dict merge $filters [owner $store $uid]]] {
        set statement [db_where $statement [db_eq [db_col $key {*}$options] $value]]
    }
    return $statement
}

proc ::ttrek::web::address_book::check_role {role} {
    if {$role ni {shipping billing}} {throw {TTREK DATA 422} "Choose shipping or billing."}
}

proc ::ttrek::web::address_book::address_rows {store uid role {filters {}} {defaultOnly false}} {
    set query [db_select [db_table web_addresses -as a] -expr {
        a.*, shipping_default.address_id AS shipping_id, billing_default.address_id AS billing_id
    }]
    set query [db_join $query [db_table web_address_defaults -as shipping_default] -expr {
        shipping_default.tenant=a.tenant AND shipping_default.user_id=a.user_id
        AND shipping_default.address_id=a.id AND shipping_default.role='shipping'
    } -type left]
    set query [db_join $query [db_table web_address_defaults -as billing_default] -expr {
        billing_default.tenant=a.tenant AND billing_default.user_id=a.user_id
        AND billing_default.address_id=a.id AND billing_default.role='billing'
    } -type left]
    if {$defaultOnly || $role ne "all"} {
        check_role $role
        dict set filters $role 1
    }
    if {$defaultOnly} {
        set query [db_where $query [db_is_not_null [db_col address_id -table ${role}_default]]]
    }
    set query [scoped $store $uid $query $filters a]
    set query [db_order_by $query -expr {a.created_at ASC, a.id ASC}]
    lmap row [dict get [db_execute [dict get $store -connection] $query] rows] {
        decode_address $store $uid $row
    }
}

proc ::ttrek::web::address_book::decode_address {store uid row} {
    variable encrypted
    variable lengths
    set id [dict get $row id]
    set revision [dict get $row revision]
    set entry [dict filter $row key id revision created_at updated_at {*}[dict keys $lengths]]
    foreach field $encrypted {
        dict set entry $field [::ttrek::web::user::unseal $store [dict get $row $field] [list address $uid $id $field]]
    }
    dict set entry roles {}
    foreach role {shipping billing} {
        if {[dict get $row $role]} {dict lappend entry roles $role}
        dict set entry default_$role [dict exists $row ${role}_id]
    }
    # Keep the existing public version and opaque checkout selection.
    dict set entry version $revision
    dict set entry selection $id.$revision
    dict set entry display [display $entry]
    return $entry
}

proc ::ttrek::web::address_book::list_addresses {store uid {role all}} {
    address_rows $store $uid $role
}

proc ::ttrek::web::address_book::get_address {store uid id} {
    set entry [lindex [address_rows $store $uid all [dict create id $id]] 0]
    if {$entry eq {}} {throw {TTREK DATA 404} "Address unavailable."}
    return $entry
}

proc ::ttrek::web::address_book::get_default {store uid role} {
    lindex [address_rows $store $uid $role {} true] 0
}

proc ::ttrek::web::address_book::resolve {store uid role selection} {
    variable lengths
    if {[regexp {^([0-9A-Za-z]{27})\.([0-9A-Za-z]{27})$} $selection -> id revision]} {
        set entry [lindex [address_rows $store $uid $role [dict create id $id revision $revision]] 0]
        if {$entry ne {}} {return [dict filter $entry key {*}[dict keys $lengths]]}
    }
    throw {TTREK DATA 409} "The selected address changed. Review your addresses again."
}

proc ::ttrek::web::address_book::address_values {store uid id fields roles enabled creating} {
    variable encrypted
    if {![llength $roles]} {throw {TTREK DATA 422} "Choose shipping or billing."}
    foreach role $roles {check_role $role}
    set values [normalize $fields $enabled]
    foreach field $encrypted {
        # Disabled controls must not overwrite previously stored details.
        if {!$creating && $field in {organization line2 phone} && $field ni $enabled} {
            dict unset values $field
            continue
        }
        dict set values $field [::ttrek::web::user::seal $store [dict get $values $field] [list address $uid $id $field]]
    }
    foreach role {shipping billing} {dict set values $role [expr {$role in $roles}]}
    dict set values revision [::ksuid::generate_ksuid]
    dict set values updated_at [clock microseconds]
    return $values
}

proc ::ttrek::web::address_book::conflict {} {
    throw {TTREK DATA 409} "Your addresses changed. Reload and try again."
}

proc ::ttrek::web::address_book::create_address {store uid fields roles {enabled phone}} {
    set db [dict get $store -connection]
    set id [::ksuid::generate_ksuid]
    set values [address_values $store $uid $id $fields $roles $enabled true]
    dict set values id $id
    dict set values created_at [dict get $values updated_at]
    db_transaction $db {
        # A bounded, unique slot enforces capacity even if two workers see the same gap.
        set query [scoped $store $uid [db_select web_addresses -columns slot]]
        set slot 1
        foreach row [dict get [db_execute $db [db_order_by $query slot]] rows] {
            if {[dict get $row slot] != $slot} break
            incr slot
        }
        if {$slot > 50} {throw {TTREK DATA 422} "Your address book is full."}
        dict set values slot $slot
        set query [db_values [db_insert web_addresses] [bindings [dict merge $values [owner $store $uid]]] -expressions]
        if {[db_dialect $db] ne "mysql"} {
            set query [db_on_conflict $query {tenant user_id slot} {}]
        }
        try {
            if {[dict get [db_execute $db $query] rowcount] != 1} {conflict}
        } trap {TDBC CONSTRAINT_VIOLATION 23000 MYSQL 1062} {} {conflict}
        get_address $store $uid $id
    }
}

proc ::ttrek::web::address_book::update_address {store uid id revision fields roles {enabled phone}} {
    set db [dict get $store -connection]
    set values [address_values $store $uid $id $fields $roles $enabled false]
    db_transaction $db {
        set query [db_values [db_update web_addresses] [bindings $values] -expressions]
        set query [scoped $store $uid $query [dict create id $id revision $revision]]
        if {[dict get [db_execute $db $query] rowcount] != 1} {conflict}
        foreach role {shipping billing} {
            if {$role ni $roles} {
                db_execute $db [scoped $store $uid [db_delete web_address_defaults] [dict create address_id $id role $role]]
            }
        }
        get_address $store $uid $id
    }
}

proc ::ttrek::web::address_book::delete_address {store uid id revision confirmation} {
    if {![::ttrek::web::user::verify_tag $store $confirmation [list $uid $id $revision] address-book-remove]} {
        throw {TTREK DATA 403} "Invalid removal confirmation."
    }
    # The composite foreign key removes both defaults in the same statement.
    set query [scoped $store $uid [db_delete web_addresses] [dict create id $id revision $revision]]
    set db [dict get $store -connection]
    db_transaction $db {
        if {[dict get [db_execute $db $query] rowcount] != 1} {conflict}
    }
    return {}
}

proc ::ttrek::web::address_book::set_default {store uid role id revision} {
    check_role $role
    set db [dict get $store -connection]
    db_transaction $db {
        # Lock the eligible row against edits and deletion without expiring checkout selections.
        set query [db_values [db_update web_addresses] [bindings [dict create updated_at [clock microseconds]]] -expressions]
        set query [scoped $store $uid $query [dict create id $id revision $revision $role 1]]
        if {[dict get [db_execute $db $query] rowcount] != 1} {
            if {[dict get [get_address $store $uid $id] revision] ne $revision} {conflict}
            throw {TTREK DATA 422} "Choose an eligible address."
        }
        set values [dict merge [owner $store $uid] [dict create role $role address_id $id]]
        set query [db_values [db_insert web_address_defaults] [bindings $values] -expressions]
        if {[db_dialect $db] eq "mysql"} {
            db_execute $db [scoped $store $uid [db_delete web_address_defaults] [dict create role $role]]
        } else {
            set query [db_on_conflict $query {tenant user_id role} [dict create address_id $id]]
        }
        try {
            db_execute $db $query
        } trap {TDBC CONSTRAINT_VIOLATION 23000 MYSQL 1062} {} {conflict}
    }
    return {}
}
