#!/usr/bin/perl -w

use strict;
use warnings;
use lib '.', 't/lib';
use if -d 'blib' => 'blib';

use Test::More tests => 49;
use File::Temp ();
use File::Spec ();
use File::Path ();

use ExtUtils::XSpp;
use ExtUtils::XSpp::Driver;
use ExtUtils::XSpp::Parser;
use ExtUtils::XSpp::Typemap;
use ExtUtils::XSpp::Typemap::simple;
use ExtUtils::XSpp::Typemap::wrapper;
use ExtUtils::XSpp::Exception::code;
use ExtUtils::XSpp::Exception::object;
use ExtUtils::XSpp::Exception::perlcode;
use ExtUtils::XSpp::Node::Type;
use ExtUtils::XSpp::Node::Argument;
use ExtUtils::XSpp::Node::Function;
use ExtUtils::XSpp::Node::Member;

sub gen {
    my $xsp = shift;
    ExtUtils::XSpp::Typemap::reset_typemaps();
    my $d = ExtUtils::XSpp::Driver->new( string => $xsp );
    my $out = $d->generate;
    ExtUtils::XSpp::Typemap::reset_typemaps();
    return $out;
}

# 1. %alias generated croak(...) has balanced parentheses
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
%package{Foo};
int foo(int a) %alias{bar = 1};
XSP
    unlike($out, qr/\(int\)ix\)\)/,
        '%alias croak() has no extra closing paren');
}

# 2. Exception::object emits objsv, not exception_object; missing arg croaks
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
%package{Foo};
%exception{myObj}{SomeExc}{object}{PerlExc};
int foo() %catch{myObj};
XSP
    like($out, qr/sv_setsv\(errsv,\s*objsv\)/, 'Exception::object uses objsv');
    unlike($out, qr/exception_object/,
        'Exception::object does not reference exception_object');

    my $exc_t = ExtUtils::XSpp::Node::Type->new(base => 'SomeExc');
    for my $sub (qw(object code perlcode)) {
        my $pkg = "ExtUtils::XSpp::Exception::$sub";
        eval { $pkg->new(name => "empty_$sub", type => $exc_t) };
        like($@, qr/\S/,
            "Exception::$sub croaks at init() when arg is missing");
        eval { $pkg->new(name => "ws_$sub", type => $exc_t, arg1 => "  \n\t ") };
        like($@, qr/\S/,
            "Exception::$sub croaks at init() when arg is whitespace-only");
    }
}

# 3. Multiple inheritance uses av_push, not av_store(isa, 0, ...)
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
class Derived : public Base1, public Base2 {
    void m();
};
XSP
    like($out, qr/av_push\(\s*isa,\s*newSVpv\(\s*"Base1"/,
        'Base1 pushed to @ISA');
    like($out, qr/av_push\(\s*isa,\s*newSVpv\(\s*"Base2"/,
        'Base2 pushed to @ISA');
}

# 4. Lexer handles special blocks and comments at EOF without trailing newline
{
    my $out;
    eval {
        local $SIG{ALRM} = sub { die "TIMEOUT\n" };
        alarm 2;
        $out = gen("%module{Foo};\n%{\nint x = 1; %}");
        alarm 0;
    };
    alarm 0;
    is($@, '', 'special block at EOF without trailing newline does not hang');
    like(($out || {})->{'-'} || '', qr/int x = 1;/,
        'special block content emitted');

    my $eof_comment = eval {
        open local *STDERR, '>', \my $err;
        gen("%module{Foo};\n// trailing comment");
    };
    ok(!$@ && defined $eof_comment,
        '// comment at EOF without newline parses cleanly');
}

# 5. value_list in XSP.yp uses $_[3] not $_[2]
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
%package{Foo};
%typemap{Bar}{simple};
void foo(Bar b = Bar(1, 2));
XSP
    like($out, qr/Bar\(1,\s*2\)/,
        'multi-arg default value Bar(1, 2) preserved');
}

# 6. class_static codegen & package_static ST() index
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
%typemap{int}{parsed}{
    %precall_code{% check_int($PerlVar, $CVar) %};
};
class Foo {
    class_static int cs(int a);
    package_static int ps(int a);
};
XSP
    like($out, qr/static int\s+Foo::cs/,
        'class_static emits static return type');
    like($out, qr/RETVAL = Foo::cs\(\s*a\s*\)/, 'class_static calls Foo::cs');
    like($out, qr/check_int\(ST\(0\),\s*a\)/,
        'package_static arg 0 uses ST(0)');
}

# 7. Exception::perlcode joins lines with \n
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
%package{Foo};
%exception{myPerl}{SomeExc}{perlcode}{%my $x = 1;
die $x;%};
int foo() %catch{myPerl};
XSP
    like($out, qr/"my \$x = 1;\\n"\n\s*"die \$x;"/,
        'perlcode preserves newlines between C strings');
}

# 8. Node::Argument::print preserves default value 0
{
    my $arg = ExtUtils::XSpp::Node::Argument->new(
        type    => ExtUtils::XSpp::Node::Type->new(base => 'int'),
        name    => 'x',
        default => 0,
    );
    is($arg->print, 'int x = 0', 'Argument::print preserves default 0');
}

# 9. Node::Type pointer depth > 1 and pointer+reference print
{
    my $t2 = ExtUtils::XSpp::Node::Type->new(base => 'char', pointer => 2);
    is($t2->is_pointer, 2, 'pointer => 2 preserved');

    my $pr = ExtUtils::XSpp::Node::Type->new(
        base      => 'Foo',
        pointer   => 1,
        reference => 1,
    );
    is($pr->print, 'Foo*&', 'Type::print emits Foo*&');
}

# 10. %alias with reference return type / call_function_code
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
class Foo {
    Foo& get_self() %alias{get_me = 1};
};
XSP
    like($out, qr/if\s*\(ix == 0\)/,
        '%alias with reference return dispatches ix == 0');
    like($out, qr/else if\s*\(ix == 1\)/,
        '%alias with reference return dispatches ix == 1');
}

# 11. Driver::generate prepends TYPEMAP to first XS file with MODULE=, not .h
{
    my $out = gen(<<'XSP');
%loadplugin{feature::default_xs_typemap};
%file{foo.h};
%{
/* C header */
%}
%file{out.xs};
%module{Foo};
class Foo {
    void m();
};
%file{-};
XSP
    unlike($out->{'-'}, qr/^TYPEMAP:/m,
        'stdout does not get TYPEMAP when no MODULE= there');
    unlike($out->{'foo.h'}, qr/^TYPEMAP:/m,
        'C header file does not get TYPEMAP');
    like($out->{'out.xs'}, qr/^TYPEMAP:/m,
        'redirected XS file with MODULE= gets TYPEMAP');
}

# 12. Driver::generate fails when a --typemap file has a syntax error
{
    my $dir = File::Temp::tempdir(CLEANUP => 1);
    my $tm_file = File::Spec->catfile($dir, 'bad.xsp');
    open my $fh, '>', $tm_file or die $!;
    print $fh "this is not valid xspp syntax ;;;\n";
    close $fh;

    my $d = ExtUtils::XSpp::Driver->new(
        typemaps => [$tm_file],
        string   => "%module{Foo};\n",
    );
    # Silence expected yyerror STDERR
    my $res;
    {
        open local *STDERR, '>', \my $err;
        $res = $d->generate;
    }
    ok(!$res, 'Driver::generate returns failure on invalid typemap file');
}

# 13. Typemap::wrapper delegates xs_type, xs_input_code, xs_output_code, name
{
    my $int_t = ExtUtils::XSpp::Node::Type->new(base => 'int');
    my $tm = ExtUtils::XSpp::Typemap::simple->new(
        type           => $int_t,
        name           => 'wrapped_int',
        xs_type        => 'T_IV',
        xs_input_code  => 'IN',
        xs_output_code => 'OUT',
    );
    my $w = ExtUtils::XSpp::Typemap::wrapper->new(typemap => $tm);
    is($w->name, 'wrapped_int', 'wrapper->name');
    is($w->xs_type, 'T_IV', 'wrapper->xs_type');
    is($w->xs_input_code, 'IN', 'wrapper->xs_input_code');
    is($w->xs_output_code, 'OUT', 'wrapper->xs_output_code');
}

# 14. Typemap::reset_typemaps clears %TypemapsByName
{
    ExtUtils::XSpp::Typemap::reset_typemaps();
    my $t = ExtUtils::XSpp::Node::Type->new(base => 'CustomNamed');
    my $tm = ExtUtils::XSpp::Typemap::simple->new(
        type => $t,
        name => 'custom_named_tm',
    );
    ExtUtils::XSpp::Typemap::add_typemap_for_type($t, $tm);
    ExtUtils::XSpp::Typemap::reset_typemaps();

    my $t2 = ExtUtils::XSpp::Node::Type->new(base => 'Other');
    eval { ExtUtils::XSpp::Typemap::create('custom_named_tm', type => $t2) };
    like($@, qr/\S/,
        'create() cannot instantiate named typemap after reset_typemaps()');
}

# 15. Class-header %any tag invokes class tag plugins
{
    my $res = eval {
        open local *STDERR, '>', \my $err;
        gen(<<'XSP');
%module{Foo};
%loadplugin{TestNewNodesPlugin};
class Foo %MyComment %catch{nothing} {
    void m();
};
XSP
    };
    my $out = ($res || {})->{'-'} || '';
    like($out, qr{// class Foo},
        'class-header %MyComment invokes class tag plugin');
}

# 16. Member %get/%set uses call_function_code / call_parameter_code
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
class Bar { };
class Foo {
    Bar& member %get %set;
};
XSP
    like($out, qr/RETVAL = new Bar\(\s*THIS->member\s*\)/,
        'reference member getter uses call_function_code');
    like($out, qr/THIS->member = \*\(\s*value\s*\)/,
        'reference member setter uses call_parameter_code');
}

# 17. Node::Function::print with :: in %name and no %module dies cleanly
{
    my $f = ExtUtils::XSpp::Node::Function->new(
        cpp_name  => 'foo',
        perl_name => 'Pkg::foo',
        ret_type  => ExtUtils::XSpp::Node::Type->new(base => 'void'),
    );
    $f->resolve_typemaps;
    $f->resolve_exceptions;
    eval { $f->print({ current_module => undef }) };
    like($@, qr/No current module/, 'dies with clear missing %module message');
}

# 18. get_lex_mode returns top of stack [-1]
{
    my $p = ExtUtils::XSpp::Grammar->new;
    ExtUtils::XSpp::Grammar::push_lex_mode($p, 'outer');
    ExtUtils::XSpp::Grammar::push_lex_mode($p, 'inner');
    is(ExtUtils::XSpp::Grammar::get_lex_mode($p), 'inner',
        'get_lex_mode returns top of stack');
}

# 19. Parser::get_errors returns error list after parse error
{
    my $p = ExtUtils::XSpp::Parser->new(string => "invalid ;;; syntax\n");
    {
        open local *STDERR, '>', \my $err;
        $p->parse;
    }
    my @errors = eval { $p->get_errors };
    is($@, '', 'get_errors does not die');
    ok(scalar(@errors) > 0, 'get_errors returns recorded parse errors');
}

# 20. Parser::load_plugin preserves compile error in Plugin namespace
{
    my $dir = File::Temp::tempdir(CLEANUP => 1);
    my $pdir = File::Spec->catdir($dir, 'ExtUtils', 'XSpp', 'Plugin');
    File::Path::mkpath($pdir);
    my $pfile = File::Spec->catfile($pdir, 'BrokenCompileTest.pm');
    open my $fh, '>', $pfile or die $!;
    print $fh "package ExtUtils::XSpp::Plugin::BrokenCompileTest;\n"
            . "BEGIN { die 'BOOM_COMPILE_ERROR'; }\n1;\n";
    close $fh;

    local @INC = ($dir, @INC);
    my $p = ExtUtils::XSpp::Parser->new(string => '');
    eval { $p->load_plugin('BrokenCompileTest') };
    like($@, qr/BOOM_COMPILE_ERROR/,
        'preserves compilation error from Plugin namespace');
}

# 21. long double parses as a valid type
{
    my $res = eval {
        open local *STDERR, '>', \my $err;
        gen(<<'XSP');
%module{Foo};
%package{Foo};
long double ld_id(long double x);
XSP
    };
    my $out = $res ? $res->{'-'} : undef;
    ok(!$@ && defined $out, 'long double parses cleanly');
    like($out || '', qr/long double\s+ld_id\(\s*long double x\s*\)/,
        'long double emitted');

    my $bad = eval {
        open local *STDERR, '>', \my $err;
        gen("%module{Foo};\n%package{Foo};\nunsigned double bad(int x);\n");
    };
    ok(!$bad, 'unsigned double is rejected by grammar');
}

# 22. Node::Function arg_typemap(-1) and Node::Member::_setter error message
{
    my $f = ExtUtils::XSpp::Node::Function->new(
        cpp_name => 'foo',
        ret_type => ExtUtils::XSpp::Node::Type->new(base => 'void'),
        arguments => [
            ExtUtils::XSpp::Node::Argument->new(
                type => ExtUtils::XSpp::Node::Type->new(base => 'int'),
                name => 'a',
            ),
        ],
    );
    $f->resolve_typemaps;
    eval { $f->arg_typemap(-1) };
    like($@, qr/Invalid index/, 'arg_typemap(-1) dies with Invalid index');

    my $m = ExtUtils::XSpp::Node::Member->new(
        cpp_name => 'x',
        type     => ExtUtils::XSpp::Node::Type->new(base => 'int'),
    );
    eval { $m->_getter };
    like($@, qr/getter/, 'Member::_getter error mentions getter');
    eval { $m->_setter };
    like($@, qr/setter/, 'Member::_setter error mentions setter');
}

# 23. Lexer strips \r on CRLF lines (comments, preprocessor, INCLUDE, special)
{
    my $crlf = join("\r\n",
        '%module{Foo};',
        '// crlf comment',
        '#include <stdio.h>',
        '#ifdef SOME_FLAG',
        'INCLUDE: other.xs',
        '%{',
        'int crlf_raw = 1;',
        '%}',
        '#endif',
        '',
    );
    my $out = gen($crlf)->{'-'};
    unlike($out, qr/\r/, 'CRLF input leaves no stray CR in generated output');
    like($out, qr/#include <stdio\.h>\n.*int crlf_raw = 1;\n/s,
        'CRLF directives and special blocks preserve content');
}
