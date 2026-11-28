// SPDX-License-Identifier: BSD-2-Clause
// Ported from AbyssBSD-Rust lib/demangle (9a63d8e): the vector tables of src/tests.rs, verbatim.

/// v0 symbols emitted by rustc 1.99.0 (a test crate, std, and the rustc driver), with
/// the expected output cross-checked against binutils `c++filt` after removing its
/// `[hash]` crate disambiguators and `: type` const suffixes.
let v0Compiler: [(String, String)] = [
    ("_RNvCsk9g3uQ2qDQs_2dv2f1", "dv::f1"),
    ("_RNvCsk9g3uQ2qDQs_2dv4main", "dv::main"),
    ("_RNvCsk9g3uQ2qDQs_2dvu12unicode__k3a", "dv::unicode_ñ"),
    ("_RNvMs_Csk9g3uQ2qDQs_2dvNtB4_2Sq3new", "<dv::Sq>::new"),
    ("_RINvCsk9g3uQ2qDQs_2dv3rawyEB2_", "dv::raw::<u64>"),
    (
        "_RNCNvCsk9g3uQ2qDQs_2dv4mains0_0B3_",
        "dv::main::{closure#2}",
    ),
    (
        "_RNCNCNvCsk9g3uQ2qDQs_2dv4main00B5_",
        "dv::main::{closure#0}::{closure#0}",
    ),
    (
        "_RNvXs0_Csk9g3uQ2qDQs_2dvhNtB5_5Assoc3get",
        "<u8 as dv::Assoc>::get",
    ),
    (
        "_RNvXs1g_NtCsevLNFiNqfJP_4core3fmtRRReNtB6_5Debug3fmtCsk9g3uQ2qDQs_2dv",
        "<&&&str as core::fmt::Debug>::fmt",
    ),
    (
        "_RNvXsr_NtCsevLNFiNqfJP_4core3fmtSxNtB5_5Debug3fmtCsk9g3uQ2qDQs_2dv",
        "<[i64] as core::fmt::Debug>::fmt",
    ),
    (
        "_RNvMNtNtCsevLNFiNqfJP_4core3ptr9const_ptrPu13is_aligned_toCsk9g3uQ2qDQs_2dv",
        "<*const ()>::is_aligned_to",
    ),
    (
        "_RNvMNtNtCsk9g3uQ2qDQs_2dv5outer5innerINtB2_5ThingKj4_E3lenB6_",
        "<dv::outer::inner::Thing<4>>::len",
    ),
    (
        "_RINvNtNtCsk9g3uQ2qDQs_2dv5outer5inner4deepAxj3_EB6_",
        "dv::outer::inner::deep::<[i64; 3]>",
    ),
    (
        "_RINvNtNtCsk9g3uQ2qDQs_2dv5outer5inner4deepThcRefEEB6_",
        "dv::outer::inner::deep::<(u8, char, &str, f32)>",
    ),
    (
        "_RNvXCsk9g3uQ2qDQs_2dvNtB2_2SqNtB2_5Shape4area",
        "<dv::Sq as dv::Shape>::area",
    ),
    (
        "_RNvYNtCsk9g3uQ2qDQs_2dv2SqNtB4_5Shape4nameB4_",
        "<dv::Sq as dv::Shape>::name",
    ),
    (
        "_RINvMs2_NtCsevLNFiNqfJP_4core3fmtNtB6_9Arguments3newKj2_Kj1_ECsk9g3uQ2qDQs_2dv",
        "<core::fmt::Arguments>::new::<2, 1>",
    ),
    (
        "_RNvNvMs_NtCs1C1lLj4PWSY_5alloc3vecINtB6_3VecppE7set_len18precondition_checkCsk9g3uQ2qDQs_2dv",
        "<alloc::vec::Vec<_, _>>::set_len::precondition_check",
    ),
    (
        "_RNSNvYNCINvNtCsgHYyB3hU8Ec_3std2rt10lang_startuE0INtNtNtCsevLNFiNqfJP_4core3ops8function6FnOnceuE9call_once6vtableCsk9g3uQ2qDQs_2dv",
        "<std::rt::lang_start<()>::{closure#0} as core::ops::function::FnOnce<()>>::call_once::{shim:vtable#0}",
    ),
    (
        "_RINvNtNtCsgHYyB3hU8Ec_3std3sys9backtrace28___rust_begin_short_backtraceFEuuECsk9g3uQ2qDQs_2dv",
        "std::sys::backtrace::__rust_begin_short_backtrace::<fn(), ()>",
    ),
    (
        "_RNvMs_NtNtCsk9g3uQ2qDQs_2dv5outer5innerINtB4_4FlagKb1_Kc78_Kln5_E4showB8_",
        "<dv::outer::inner::Flag<true, 'x', -5>>::show",
    ),
    (
        "_RINvXs_NvMNtCs1C1lLj4PWSY_5alloc5sliceSp9to_vec_inhNtB5_10ConvertVec6to_vecNtNtBa_5alloc6GlobalECsgHYyB3hU8Ec_3std",
        "<u8 as <[_]>::to_vec_in::ConvertVec>::to_vec::<alloc::alloc::Global>",
    ),
    (
        "_RNSNvYNCNvCsk9g3uQ2qDQs_2dv4mains3_0INtNtNtCsevLNFiNqfJP_4core3ops8function6FnOnceThEE9call_once6vtableB8_",
        "<dv::main::{closure#5} as core::ops::function::FnOnce<(u8,)>>::call_once::{shim:vtable#0}",
    ),
    (
        "_RNvYNvYeNtNtCs1C1lLj4PWSY_5alloc6borrow7ToOwned8to_ownedINtNtNtCsevLNFiNqfJP_4core3ops8function6FnOnceTReEE9call_onceCsk9g3uQ2qDQs_2dv",
        "<<str as alloc::borrow::ToOwned>::to_owned as core::ops::function::FnOnce<(&str,)>>::call_once",
    ),
    (
        "_RINvMNtCsevLNFiNqfJP_4core6optionINtB3_6OptionReE11map_or_elseNtNtCs1C1lLj4PWSY_5alloc6string6StringNCNvNtB12_3fmt6format0NvYeNtNtB12_6borrow7ToOwned8to_ownedECsk9g3uQ2qDQs_2dv",
        "<core::option::Option<&str>>::map_or_else::<alloc::string::String, alloc::fmt::format::{closure#0}, <str as alloc::borrow::ToOwned>::to_owned>",
    ),
    (
        "_RINvNtCsevLNFiNqfJP_4core3ptr9drop_glueINtNtCs1C1lLj4PWSY_5alloc5boxed3BoxDINtNtNtB4_3ops8function2FnThEEp6OutputhNtNtB4_6marker4SendNtB1Q_4SyncEL_EECsk9g3uQ2qDQs_2dv",
        "core::ptr::drop_glue::<alloc::boxed::Box<dyn core::ops::function::Fn<(u8,), Output = u8> + core::marker::Send + core::marker::Sync>>",
    ),
    (
        "_RNvXsv_NtCs1C1lLj4PWSY_5alloc5boxedINtB5_3BoxDINtNtNtCsevLNFiNqfJP_4core3ops8function2FnThEEp6OutputhNtNtBP_6marker4SendNtB1D_4SyncEL_EIBJ_B1o_E4callCsk9g3uQ2qDQs_2dv",
        "<alloc::boxed::Box<dyn core::ops::function::Fn<(u8,), Output = u8> + core::marker::Send + core::marker::Sync> as core::ops::function::Fn<(u8,)>>::call",
    ),
    (
        "_RINvCsk9g3uQ2qDQs_2dv2hrFG_RL0_hERL0_hEB2_",
        "dv::hr::<for<'a> fn(&'a u8) -> &'a u8>",
    ),
    (
        "_RINvCsk9g3uQ2qDQs_2dv2hrFK6systemEuEB2_",
        "dv::hr::<extern \"system\" fn()>",
    ),
    (
        "_RINvCsk9g3uQ2qDQs_2dv2hrFKClElEB2_",
        "dv::hr::<extern \"C\" fn(i32) -> i32>",
    ),
    (
        "_RINvCsk9g3uQ2qDQs_2dv2hrFUKCOhvElEB2_",
        "dv::hr::<unsafe extern \"C\" fn(*mut u8, ...) -> i32>",
    ),
    (
        "_RINvCsk9g3uQ2qDQs_2dv2hrINtNtCsevLNFiNqfJP_4core6option6OptionQAPhj2_EEB2_",
        "dv::hr::<core::option::Option<&mut [*const u8; 2]>>",
    ),
    (
        "_RINvCsk9g3uQ2qDQs_2dv2hrRDG_INtNtNtCsevLNFiNqfJP_4core3ops8function2FnTRL0_hEEp6OutputRL0_hEL_EB2_",
        "dv::hr::<&dyn for<'a> core::ops::function::Fn<(&'a u8,), Output = &'a u8>>",
    ),
    (
        "_RINvCsk9g3uQ2qDQs_2dv2hrTOnoisfuAcj0_EEB2_",
        "dv::hr::<(*mut i128, u128, isize, i16, f32, (), [char; 0])>",
    ),
    (
        "_RINvMs3_Csk9g3uQ2qDQs_2dvINtB6_3GenaE6methodNtNtCs1C1lLj4PWSY_5alloc6string6StringEB6_",
        "<dv::Gen<i8>>::method::<alloc::string::String>",
    ),
    (
        "_RNvXs4_Csk9g3uQ2qDQs_2dvINtB5_3GenReEINtB5_5VisitQSaE5visit",
        "<dv::Gen<&str> as dv::Visit<&mut [i8]>>::visit",
    ),
    (
        "_RNvMs1_Csk9g3uQ2qDQs_2dvINtB5_3BigKoffffffffffffffffffffffffffffffff_E1vB5_",
        "<dv::Big<340282366920938463463374607431768211455>>::v",
    ),
    (
        "_RNvMs2_Csk9g3uQ2qDQs_2dvINtB5_3NegKxn8000000000000000_E1vB5_",
        "<dv::Neg<-9223372036854775808>>::v",
    ),
    (
        "_RNvNtNtCsgHYyB3hU8Ec_3std6thread11main_thread4MAIN.0",
        "std::thread::main_thread::MAIN",
    ),
    (
        "_RNCINvNtNtCsgHYyB3hU8Ec_3std6thread7current17with_current_nameNCNCNvNtB8_9panicking12default_hook00uE0B8_",
        "std::thread::current::with_current_name::<std::panicking::default_hook::{closure#0}::{closure#0}, ()>::{closure#0}",
    ),
    (
        "_RNnNvNtCseca8QvGOu3U_10rustc_lint8internal14BAD_OPT_ACCESS0",
        "rustc_lint::internal::BAD_OPT_ACCESS",
    ),
    (
        "_RNcNtNtNtNtCs8HMaf5nuCYM_12rustc_middle3mir6syntax7Operand4Copy0",
        "rustc_middle::mir::syntax::Operand::Copy",
    ),
    (
        "_RNvXs_NtCs1bRX4niITE5_4test5statsSdNtB4_5Stats3max",
        "<[f64] as test::stats::Stats>::max",
    ),
    (
        "_RINvMs2_NtCsbf9XTTZXLAs_4jiff4spanNtB6_4Span15try_days_rangedINtNtNtB8_4util8rangeint5ri128Knn80000000000000000000000000000000_Kn7fffffffffffffffffffffffffffffff_EEB8_",
        "<jiff::span::Span>::try_days_ranged::<jiff::util::rangeint::ri128<-170141183460469231731687303715884105728, 170141183460469231731687303715884105727>>",
    ),
    (
        "_RNvNtCsk9g3uQ2qDQs_2dvu10wgv71a119eu7kdvt68h",
        "dv::日本語::関数",
    ),
    ("_RNvCsk9g3uQ2qDQs_2dvu12unicode__k3a", "dv::unicode_ñ"),
    ("_RNvCsk9g3uQ2qDQs_2dvu11gre__wna7od", "dv::grüße_ü"),
    (
        "_RNvCsk9g3uQ2qDQs_2dvu30____7hkackfecea1cbdathfdh9hlq6y",
        "dv::საჭმელად_გემრიელი_სადილი",
    ),
]

/// Hand-encoded v0 symbols for grammar rustc rarely emits (structural and
/// string constants, lifetimes, binders, ABIs), cross-checked against `c++filt`
/// where it supports them.
let v0Hand: [(String, String)] = [
    ("_RINvCs1a_1c3fooKTj1_b0_EE", "c::foo::<{(1, false)}>"),
    ("_RINvCs1a_1c3fooKTj1_EE", "c::foo::<{(1,)}>"),
    ("_RINvCs1a_1c3fooKVNtB2_3BarUE", "c::foo::<{c::Bar}>"),
    ("_RINvCs1a_1c3fooKVNtB2_3BarTj7_EE", "c::foo::<{c::Bar(7)}>"),
    (
        "_RINvCs1a_1c3fooKVNtB2_3BarS1xj7_1yc61_EE",
        "c::foo::<{c::Bar { x: 7, y: 'a' }}>",
    ),
    ("_RINvCs1a_1c3fooKRAj1_EE", "c::foo::<{&[1]}>"),
    ("_RINvCs1a_1c3fooL_RL_hE", "c::foo::<'_, &u8>"),
    (
        "_RINvCs1a_1c3fooFK9rust_callEuE",
        "c::foo::<extern \"rust-call\" fn()>",
    ),
    (
        "_RINvCs1a_1c3fooFK13system_unwindEuE",
        "c::foo::<extern \"system-unwind\" fn()>",
    ),
    ("_RINvCs1a_1c3fooDNtB2_3BarEL_E", "c::foo::<dyn c::Bar>"),
    (
        "_RNvYINtCs1a_1c3BazhENtB5_3Bar3foo",
        "<c::Baz<u8> as c::Bar>::foo",
    ),
    ("_RNvMs_Cs1a_1cINtB4_3BazhE3new", "<c::Baz<u8>>::new"),
    ("_RINvCs1a_1c3fooKe68c3a9_E", "c::foo::<\"hé\">"),
    ("_RINvCs1a_1c3fooKe22275c_E", "c::foo::<\"\\\"'\\\\\">"),
    (
        "_RINvCs1a_1c3fooFG_RL0_DNtB2_3BarEL0_EuE",
        "c::foo::<for<'a> fn(&'a dyn c::Bar + 'a)>",
    ),
]

/// Legacy symbols from the same test crate built with
/// `-C symbol-mangling-version=legacy`.
let legacy: [(String, String)] = [
    (
        "_ZN2dv12Gen$LT$T$GT$6method17h41ff3fe4c16611c0E",
        "dv::Gen<T>::method",
    ),
    ("_ZN2dv13unicode_$uf1$17haa6a90dea5a29507E", "dv::unicode_ñ"),
    (
        "_ZN2dv4main28_$u7b$$u7b$closure$u7d$$u7d$17h8f07e8a2bced45d6E",
        "dv::main::{{closure}}",
    ),
    (
        "_ZN2dv4main28_$u7b$$u7b$closure$u7d$$u7d$28_$u7b$$u7b$closure$u7d$$u7d$17hafc1c0f284541bcbE",
        "dv::main::{{closure}}::{{closure}}",
    ),
    (
        "_ZN2dv5outer5inner21Flag$LT$_$C$_$C$_$GT$4show17hdf736e0fe21212c3E",
        "dv::outer::inner::Flag<_,_,_>::show",
    ),
    (
        "_ZN32_$LT$u8$u20$as$u20$dv..Assoc$GT$3get17h78d74944af60363fE",
        "<u8 as dv::Assoc>::get",
    ),
    (
        "_ZN36_$LT$dv..Sq$u20$as$u20$dv..Shape$GT$4area17h95781c8129cf3d05E",
        "<dv::Sq as dv::Shape>::area",
    ),
    (
        "_ZN3std2rt10lang_start28_$u7b$$u7b$closure$u7d$$u7d$17h87499c7dbccb8b09E",
        "std::rt::lang_start::{{closure}}",
    ),
    (
        "_ZN5alloc3fmt6format28_$u7b$$u7b$closure$u7d$$u7d$17h82b8f8f4cbbba785E",
        "alloc::fmt::format::{{closure}}",
    ),
    (
        "_ZN84_$LT$dv..Gen$LT$$RF$str$GT$$u20$as$u20$dv..Visit$LT$$RF$mut$u20$$u5b$i8$u5d$$GT$$GT$5visit17h964f5597f6cf5ed5E",
        "<dv::Gen<&str> as dv::Visit<&mut [i8]>>::visit",
    ),
    (
        "_ZN41_$LT$bool$u20$as$u20$core..fmt..Debug$GT$3fmt17he4eb1724361e6e9eE",
        "<bool as core::fmt::Debug>::fmt",
    ),
    (
        "_ZN42_$LT$$RF$T$u20$as$u20$core..fmt..Debug$GT$3fmt17h058c851ed4f96204E",
        "<&T as core::fmt::Debug>::fmt",
    ),
]

/// The examples from the crate's specification.
let v0Spec: [(String, String)] = [
    ("_RNvCs34uFkGXw8xg_1k5TABLE", "k::TABLE"),
    (
        "_RNvXCs34uFkGXw8xg_1kNtB2_1WNtNtCs1R9DcZHJAgT_4core3fmt5Write9write_str",
        "<k::W as core::fmt::Write>::write_str",
    ),
]
