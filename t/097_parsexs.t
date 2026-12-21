#!/usr/bin/perl -w

use strict;
use warnings;
use if -d 'blib' => 'blib';

use Config;
use File::Spec ();
use File::Temp ();
use Text::ParseWords ();
use Test::More tests => 4;

use ExtUtils::ParseXS;
use ExtUtils::XSpp::Driver;
use ExtUtils::XSpp::Typemap;
use ExtUtils::XSpp::Exception;
use ExtUtils::XSpp::Node::Class;

ExtUtils::XSpp::Typemap::reset_typemaps();
ExtUtils::XSpp::Exception::reset_exceptions();
ExtUtils::XSpp::Node::Class::reset_classes();

my $cpp_stubs = <<'CPP';
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

struct SomeExc {
    const char* what() const { return "exc"; }
};

struct Bar {
    int x;
    Bar() : x(0) {}
    Bar(int a, int b) : x(a + b) {}
};

struct Base1 { virtual ~Base1() {} };
struct Base2 { virtual ~Base2() {} };

struct Derived : public Base1, public Base2 {
    int val;
    Bar bar_val;
    Derived() : val(0) {}
    int calc_val(int def = 0) { return val + def; }
    int alt_val(int def = 0) { return val + def + 1; }
    Bar& self_bar() { return bar_val; }
    Bar& alt_bar() { return bar_val; }
    static int class_st(int a) { return a * 2; }
    static int pkg_st(int a) { return a * 3; }
    void take_bar(Bar b) { (void)b; }
};

int free_fn(int a) { return a; }
int free_alt(int a) { return a + 1; }
double dbl_fn(double d) { return d; }
long double ldbl_fn(long double d) { return d; }

MODULE = CompileTest PACKAGE = CompileTest

CPP

my $xsp = <<'XSP';
%loadplugin{feature::default_xs_typemap};

%module{CompileTest};

%exception{objExc}{SomeExc}{object}{MyPerlExc};
%exception{perlExc}{SomeExc}{perlcode}{%my $x = 1;
$x + 1;%};
%exception{codeExc}{SomeExc}{code}{% croak("%s", e.what()); %};

%typemap{long double}{simple}{ %xs_type{T_NV}; };
%typemap{Bar}{simple}{ %xs_type{T_BAR_VAL};
    %xs_input_code{% $var = Bar(0, 0); %};
    %xs_output_code{% (void)$var; %};
};
%typemap{Bar*}{simple}{ %xs_type{O_OBJECT}; };
%typemap{Bar&}{reference}{ %xs_type{O_OBJECT}; };

%package{CompileTest};

int free_fn(int a) %alias{free_alt = 1} %catch{objExc};
double dbl_fn(double d) %catch{perlExc};
long double ldbl_fn(long double d) %catch{codeExc};

class Base1 { };
class Base2 { };

class Derived : public Base1, public Base2 {
    Derived();
    ~Derived();
    int val %get %set;
    Bar& bar_val %get %set;
    int calc_val(int def = 0) %alias{alt_val = 1};
    Bar& self_bar() %alias{alt_bar = 1};
    class_static int class_st(int a);
    package_static int pkg_st(int a);
    void take_bar(Bar b = Bar(1, 2));
};
XSP

my $driver = ExtUtils::XSpp::Driver->new(string => $xsp);
my $generated = $driver->generate;
ok($generated && defined $generated->{'-'}, 'XS++ generated XS output');

my $dir = File::Temp::tempdir(CLEANUP => 1);
my $xs_file  = File::Spec->catfile($dir, 'CompileTest.xs');
my $cpp_file = File::Spec->catfile($dir, 'CompileTest.cpp');

open my $xs_fh, '>', $xs_file or die "open '$xs_file': $!";
print $xs_fh $cpp_stubs . $generated->{'-'};
close $xs_fh;

my $pxs = ExtUtils::ParseXS->new;
eval {
    $pxs->process_file(
        filename   => $xs_file,
        output     => $cpp_file,
        Cplusplus  => 1,
        prototypes => 0,
    );
};
is($@, '', 'ExtUtils::ParseXS ran without dying');
is($pxs->report_error_count, 0, 'ExtUtils::ParseXS reported 0 errors');

SKIP: {
    skip 'MSVC ccflags are not compatible with g++/clang++', 1
        if $^O eq 'MSWin32' && ($Config{cc} || '') =~ /\bcl\b/i;

    my $core_dir = File::Spec->catdir($Config{archlibexp}, 'CORE');
    my $extern_h = File::Spec->catfile($core_dir, 'EXTERN.h');
    skip 'Perl CORE headers not available', 1 unless -f $extern_h;

    my $cxx;
    for my $cand (qw(c++ g++ clang++)) {
        no warnings 'exec';
        if (open my $vh, '-|', $cand, '--version') {
            my $ver = <$vh>;
            close $vh;
            if ($? == 0) {
                $cxx = $cand;
                last;
            }
        }
    }
    skip 'No C++ compiler found', 1 unless defined $cxx;

    my @cmd = (
        $cxx,
        '-fsyntax-only',
        "-I$core_dir",
        Text::ParseWords::shellwords($Config{ccflags} || ''),
        $cpp_file,
    );
    # Filter out C-only warning/std flags that g++/clang++ reject in C++ mode
    @cmd = grep {
        $_ ne ''
        && $_ !~ /^-W(?:strict-prototypes|missing-prototypes|old-style-definition|declaration-after-statement|implicit-int|bad-function-cast|nested-externs|implicit-function-declaration)$/
        && $_ !~ /^-std=c/
    } @cmd;

    my $err_tmp = File::Temp->new();
    require IPC::Open3;
    my $pid = IPC::Open3::open3(
        undef, my $out_fh, '>&' . fileno($err_tmp), @cmd
    );
    my $out = do { local $/; <$out_fh> };
    waitpid($pid, 0);
    my $rc = $?;
    seek $err_tmp, 0, 0;
    my $err = do { local $/; <$err_tmp> };
    is($rc, 0, "Generated C++ passes $cxx -fsyntax-only")
        or diag("Command: @cmd\nSTDERR:\n$err\nSTDOUT:\n$out");
}
