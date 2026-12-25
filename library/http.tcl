proc ::ttrek::web::address_book::mount {router context} {
    set options [::ttrek::web::core::mount_options $context]
    if {[dict exists $context dependencies ttrek-web-user]} {
        dict set options -user [dict get $context dependencies ttrek-web-user]
    }
    set config [::ttrek::web::core::options {-prefix /addresses -user {} -writable true -config {}} {*}$options]
    set prefix [::ttrek::web::core::normalize_prefix [dict get $config -prefix] false]
    dict set config -prefix $prefix
    if {[dict exists $context platform current]} {
        set request [dict get $context request]
        set writable [expr {[dict get $request method] eq "POST" && [dict get $request path] eq $prefix &&
            [{*}[dict get $context platform current] [dict get $context app metadata]]}]
        dict set config -writable $writable
    }
    dict set config -store [dict get $config -user -store]
    set manifest [::ttrek::web::core::manifest ttrek-web-address-book]
    set flags [::ttrek::web::core::flags [dict get $manifest inputs] [dict get $config -config] {}]
    set enabled {}
    foreach {field option} {organization show_organization line2 show_additional_address_lines phone show_contact_phone} {
        if {[dict get $flags settings.$option]} {lappend enabled $field}
    }
    dict set config -fields $enabled
    ::ttrek::web::core::install_component_routes $router
    ::ttrek::web::core::install $router [::ttrek::web::core::route_plan $manifest $prefix $config]
    return [dict create service $config connection [dict get $config -store -connection] \
        member [dict create prefix $prefix request_service [list ::ttrek::web::address_book::member $config]]]
}

proc ::ttrek::web::address_book::stylesheet {filename request context params} {
    variable root
    set css [::ttrek::web::core::read_text [file join $root assets $filename]]
    set response [::ttrek::web::core::response 200 $css {text/css; charset=utf-8}]
    dict set response headers cache-control {public, max-age=3600}
    return $response
}

proc ::ttrek::web::address_book::strings {values} {
    set fields {}
    dict for {key value} $values {dict set fields $key [list S $value]}
    list M $fields
}

# The registry exposes only declared widget templates. Render the shared inputs
# with the package template and normal escaping before embedding them in either form.
proc ::ttrek::web::address_book::presentation {name fields context enabled} {
    variable root
    set copy [list M [::ttrek::web::i18n::labels ttrek-web-address-book address_book_ui $context]]
    dict set fields copy $copy
    if {$name ni {book picker editor}} {return $fields}
    set inputs [dict filter $fields key copy usage entry form_required]
    dict set inputs show_organization [list BOOL [expr {"organization" in $enabled}]]
    dict set inputs show_additional_address_lines [list BOOL [expr {"line2" in $enabled}]]
    dict set inputs show_contact_phone [list BOOL [expr {"phone" in $enabled}]]
    set options {}
    dict for {code label} [reference countries] {lappend options [list $label $code]}
    dict set inputs countries [list L [lmap option [lsort -dictionary -index 0 $options] {
        lassign $option label code
        strings [list label $label code $code]
    }]]
    set template [::ttrek::web::core::read_text [file join $root templates fields.jinja]]
    dict set fields address_inputs [list S [::jinja2::render $template [::tjson::typed_to_json [list M $inputs]] -templates [dict create fields.jinja $template] -path fields.jinja]]
    ::ttrek::web::core::page_bundle $fields ui-blocks
}

proc ::ttrek::web::address_book::render {name fields context {enabled phone}} {
    variable root
    set fields [presentation $name $fields $context $enabled]
    set templates [::ttrek::web::core::widget_templates]
    set files [list $name]
    if {$name eq "book"} {lappend files list editor}
    foreach file $files {
        dict set templates $file.jinja [::ttrek::web::core::read_text [file join $root templates $file.jinja]]
    }
    ::jinja2::render [dict get $templates $name.jinja] [::tjson::typed_to_json [list M [::ttrek::web::core::browser_fields $fields]]] -templates $templates -path $name.jinja
}

proc ::ttrek::web::address_book::picker_fields {prefix purpose entries fields} {
    set rows {}
    set oneTime 1
    foreach entry $entries {
        set selected [expr {[dict exists $fields saved_address] ? [dict get $fields saved_address] eq [dict get $entry selection] : [dict getdef $entry default_$purpose 0]}]
        if {$selected} {set oneTime 0}
        set title [dict get $entry label]
        set details [dict get $entry display]
        if {$title eq {}} {
            set title [dict get $entry name]
            set details [join [lrange [split $details "\n"] 1 end] "\n"]
        }
        lappend rows [strings [dict replace $entry title $title details $details checked [expr {$selected ? "yes" : ""}]]]
    }
    dict create purpose [list S $purpose] prefix [list S $prefix] one_time [list BOOL $oneTime] \
        form_required [list BOOL [expr {![llength $entries]}]] entries [list L $rows] entry [strings $fields] \
        usage [list S [expr {$purpose eq "all" ? "section-address" : $purpose}]]
}

proc ::ttrek::web::address_book::picker {prefix purpose entries fields {context {}} {enabled phone}} {
    render picker [picker_fields $prefix $purpose $entries $fields] $context $enabled
}

proc ::ttrek::web::address_book::management_fields {config request context} {
    set path [dict get $config -prefix]
    set csrf [::ttrek::web::user::csrf [dict get $config -user] issue $request $context {}]
    dict create prefix [list S $path] path [list S $path] csrf [list S $csrf]
}

proc ::ttrek::web::address_book::list_fields {entries} {
    set rows [lmap row $entries {
        foreach role {shipping billing} {
            dict set row use_$role [expr {$role in [dict get $row roles] ? "yes" : ""}]
            dict set row default_$role [expr {[dict get $row default_$role] ? "yes" : ""}]
        }
        strings $row
    }]
    dict create entries [list L $rows]
}

proc ::ttrek::web::address_book::editor_fields {entry editing {message {}}} {
    dict create message [list S $message] entry [strings $entry] edit [list S $editing] \
        usage {S shipping} form_required {BOOL 1} revision [list S [dict getdef $entry revision {}]] \
        shipping [list BOOL [expr {"shipping" in [dict get $entry roles]}]] \
        billing [list BOOL [expr {"billing" in [dict get $entry roles]}]]
}

proc ::ttrek::web::address_book::new_entry {member} {
    dict create name [dict getdef $member display_name {}] roles shipping
}

proc ::ttrek::web::address_book::prepare_widget {config name props request context} {
    set member [::ttrek::web::user::current_user [dict get $config -user] $request $context]
    if {$member eq {}} {throw {TTREK DATA 401} "Sign in to use your address book."}
    set uid [dict get $member id]
    set store [dict get $config -store]
    switch -- $name {
        picker {
            set role [dict get $props role]
            set initial [dict get $props fields]
            if {[catch {dict size $initial}]} {throw {TTREK DATA 422} "Expected address fields."}
            set fields [picker_fields [dict get $config -prefix] $role [list_addresses $store $uid $role] $initial]
        }
        list {
            set entries [list_addresses $store $uid [dict get $props role]]
            set fields [dict merge [management_fields $config $request $context] [list_fields $entries]]
        }
        editor {
            set id [dict get $props id]
            if {$id eq {}} {
                set entry [new_entry $member]
            } else {
                set entry [get_address $store $uid $id]
            }
            set fields [dict merge [management_fields $config $request $context] [editor_fields $entry $id]]
        }
    }
    dict set fields embedded {BOOL 1}
    presentation $name $fields $context [dict get $config -fields]
}

proc ::ttrek::web::address_book::form_roles {form} {
    set roles {}
    foreach role {shipping billing} {
        if {[dict getdef $form $role {}] eq "1"} {lappend roles $role}
    }
    return $roles
}

proc ::ttrek::web::address_book::change {store uid form enabled} {
    set id [dict getdef $form id {}]
    set revision [dict getdef $form revision {}]
    switch -- [dict getdef $form action {}] {
        save {
            if {$id eq {}} {
                create_address $store $uid $form [form_roles $form] $enabled
            } else {
                update_address $store $uid $id $revision $form [form_roles $form] $enabled
            }
        }
        make_default {set_default $store $uid [dict getdef $form role {}] $id $revision}
        confirm_remove {delete_address $store $uid $id $revision [dict getdef $form confirmation {}]}
        default {throw {TTREK DATA 422} "Unknown address action."}
    }
}

proc ::ttrek::web::address_book::dispatch {config request context params} {
    set auth [dict get $config -user]
    set member [::ttrek::web::user::current_user $auth $request $context]
    if {$member eq {}} {return [::ttrek::web::core::response 401 "Sign in to use your address book." text/plain]}
    set uid [dict get $member id]
    set store [dict get $auth -store]
    set path [dict get $config -prefix]
    try {
        if {[dict get $request method] eq "POST"} {
            if {![dict get $config -writable]} {throw {TTREK DATA 403} "This preview is read-only."}
            set form [::ttrek::web::core::form $request 8192]
            if {![::ttrek::web::user::csrf $auth verify $request $context [dict getdef $form csrf {}]]} {
                throw {TTREK DATA 403} "Invalid form token."
            }
            if {[dict getdef $form action {}] eq "remove"} {
                set id [dict getdef $form id {}]
                set revision [dict getdef $form revision {}]
                set entry [prepare_removal $store $uid $id $revision]
                set fields [dict create prefix [list S $path] entry [strings $entry] display [list S [display $entry]] \
                    id [list S $id] revision [list S $revision] csrf [list S [dict get $form csrf]] \
                    confirmation [list S [dict get $entry confirmation]]]
                set response [::ttrek::web::core::response 200 [render confirm-remove $fields $context]]
                dict set response headers cache-control {private, no-store}
                return $response
            }
            try {
                change $store $uid $form [dict get $config -fields]
            } trap {TTREK DATA 422} {message} {
                set validationError $message
            }
            set response [::ttrek::web::core::response 303 {}]
            dict set response headers location $path
        }
        if {[dict get $request method] ne "POST" || [info exists validationError]} {
            set editing [dict getdef $request queryStringParameters edit {}]
            if {[dict getdef $request queryString {}] ne {}} {
                set query [::ttrek::web::core::form [dict create headers {content-type application/x-www-form-urlencoded} body [dict get $request queryString]] 4096]
                set editing [dict getdef $query edit {}]
            }
            if {[info exists validationError]} {set editing [dict getdef $form id {}]}
            set entries [list_addresses $store $uid]
            set entry [new_entry $member]
            if {$editing ne {}} {
                foreach row $entries {
                    if {[dict get $row id] eq $editing} {set entry $row; break}
                }
                if {![dict exists $entry id]} {throw {TTREK DATA 404} "Address unavailable."}
            }
            set message {}
            set status 200
            if {[info exists validationError]} {
                set status 422
                set message $validationError
                # Preserve the submitted revision so a retry cannot overwrite a concurrent edit.
                set entry [dict replace $form roles [form_roles $form]]
            }
            set fields [dict merge [management_fields $config $request $context] [list_fields $entries] \
                [editor_fields $entry $editing $message]]
            set response [::ttrek::web::core::response $status [render book $fields $context [dict get $config -fields]]]
        }
    } trap {TTREK DATA} {msg options} {
        set response [::ttrek::web::core::response [lindex [dict get $options -errorcode] 2] $msg text/plain]
    } trap {WEB CORE} {msg options} {
        set response [::ttrek::web::core::response 400 "Invalid address form." text/plain]
    }
    dict set response headers cache-control {private, no-store}
    return $response
}
