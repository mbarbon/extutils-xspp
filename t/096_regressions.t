#!/usr/bin/perl -w

use strict;
use warnings;
use lib '.', 't/lib';
use if -d 'blib' => 'blib';

use Test::More tests => 39;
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
    TODO: {
        local $TODO = 'Bug 1: extra closing paren in %alias croak()';
        unlike($out, qr/\(int\)ix\)\)/, '%alias croak() has no extra closing paren');
    }
}

# 2. Exception::object emits objsv, not exception_object; missing arg croaks cleanly
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
%package{Foo};
%exception{myObj}{SomeExc}{object}{PerlExc};
int foo() %catch{myObj};
XSP
    TODO: {
        local $TODO = 'Bug 2: Exception::object references undeclared exception_object';
        like($out, qr/sv_setsv\(errsv,\s*objsv\)/, 'Exception::object uses objsv');
        unlike($out, qr/exception_object/, 'Exception::object does not reference exception_object');
    }

    my $empty_obj = ExtUtils::XSpp::Exception::object->new(
        name => 'emptyObj',
        type => ExtUtils::XSpp::Node::Type->new(base => 'SomeExc'),
    );
    TODO: {
        local $TODO = 'Bug 2: missing handler arg should croak cleanly without undef warnings';
        eval { $empty_obj->handler_code };
        like($@, qr/\S/, 'Exception::object croaks when Perl class is missing');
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
    TODO: {
        local $TODO = 'Bug 3: multiple inheritance overwrites @ISA[0]';
        like($out, qr/av_push\(\s*isa,\s*newSVpv\(\s*"Base1"/, 'Base1 pushed to @ISA');
        like($out, qr/av_push\(\s*isa,\s*newSVpv\(\s*"Base2"/, 'Base2 pushed to @ISA');
    }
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
    TODO: {
        local $TODO = 'Bug 4: special block at EOF without trailing newline hangs lexer';
        is($@, '', 'special block at EOF without trailing newline does not hang');
        like(($out || {})->{'-'} || '', qr/int x = 1;/, 'special block content emitted');
    }

    my $eof_comment = eval {
        open local *STDERR, '>', \my $err;
        gen("%module{Foo};\n// trailing comment");
    };
    TODO: {
        local $TODO = 'Bug 4: // comment at EOF without trailing newline';
        ok(!$@ && defined $eof_comment, '// comment at EOF without newline parses cleanly');
    }
}

# 5. value_list in XSP.yp uses $_[3] not $_[2]
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
%package{Foo};
%typemap{Bar}{simple};
void foo(Bar b = Bar(1, 2));
XSP
    TODO: {
        local $TODO = 'Bug 5: value_list uses $_[2] (COMMA) instead of $_[3]';
        like($out, qr/Bar\(1,\s*2\)/, 'multi-arg default value Bar(1, 2) preserved');
    }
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
    TODO: {
        local $TODO = 'Bug 6: class_static unimplemented and package_static ST() off-by-one';
        like($out, qr/static int\s+Foo::cs/, 'class_static emits static return type');
        like($out, qr/RETVAL = Foo::cs\(\s*a\s*\)/, 'class_static calls Foo::cs');
        like($out, qr/check_int\(ST\(0\),\s*a\)/, 'package_static arg 0 uses ST(0)');
    }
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
    TODO: {
        local $TODO = 'Bug 7: Exception::perlcode concatenates lines without newlines';
        like($out, qr/"my \$x = 1;\\n"\n\s*"die \$x;"/, 'perlcode preserves newlines between C strings');
    }
}

# 8. Node::Argument::print preserves default value 0
{
    my $arg = ExtUtils::XSpp::Node::Argument->new(
        type    => ExtUtils::XSpp::Node::Type->new(base => 'int'),
        name    => 'x',
        default => 0,
    );
    TODO: {
        local $TODO = 'Bug 8: Node::Argument::print drops default value 0';
        is($arg->print, 'int x = 0', 'Argument::print preserves default 0');
    }
}

# 9. Node::Type pointer depth > 1 and pointer+reference print
{
    my $t2 = ExtUtils::XSpp::Node::Type->new(base => 'char', pointer => 2);
    TODO: {
        local $TODO = 'Bug 9: Node::Type clamps pointer => 2 to 1';
        is($t2->is_pointer, 2, 'pointer => 2 preserved');
    }

    my $pr = ExtUtils::XSpp::Node::Type->new(
        base      => 'Foo',
        pointer   => 1,
        reference => 1,
    );
    TODO: {
        local $TODO = 'Bug 9: Node::Type::print drops & when is_pointer is set';
        is($pr->print, 'Foo*&', 'Type::print emits Foo*&');
    }
}

# 10. %alias with reference return type / call_function_code
{
    my $out = gen(<<'XSP')->{'-'};
%module{Foo};
class Foo {
    Foo& get_self() %alias{get_me = 1};
};
XSP
    TODO: {
        local $TODO = 'Bug 10: %alias ignored when call_function_code is defined';
        like($out, qr/if\s*\(ix == 0\)/, '%alias with reference return dispatches ix == 0');
        like($out, qr/else if\s*\(ix == 1\)/, '%alias with reference return dispatches ix == 1');
    }
}

# 11. Driver::generate prepends TYPEMAP to redirected file when '-' only has preamble
{
    my $out = gen(<<'XSP');
%module{Foo};
%loadplugin{feature::default_xs_typemap};
%file{out.xs};
class Foo {
    void m();
};
%file{-};
XSP
    TODO: {
        local $TODO = 'Bug 11: TYPEMAP always prepended to stdout even when redirected';
        unlike($out->{'-'}, qr/^TYPEMAP:/m, 'stdout does not get TYPEMAP when only preamble');
        like($out->{'out.xs'}, qr/^TYPEMAP:/m, 'redirected file gets TYPEMAP');
    }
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
    TODO: {
        local $TODO = 'Bug 12: Driver::generate ignores typemap parse failure';
        ok(!$res, 'Driver::generate returns failure on invalid typemap file');
    }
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
    TODO: {
        local $TODO = 'Bug 13: Typemap::wrapper missing xs_type/xs_input_code/xs_output_code/name delegation';
        is($w->name, 'wrapped_int', 'wrapper->name');
        is($w->xs_type, 'T_IV', 'wrapper->xs_type');
        is($w->xs_input_code, 'IN', 'wrapper->xs_input_code');
        is($w->xs_output_code, 'OUT', 'wrapper->xs_output_code');
    }
}

# 14. Typemap::reset_typemaps clears %TypemapsByName
{
    ExtUtils::XSpp::Typemap::reset_typemaps();
    my $t = ExtUtils::XSpp::Node::Type->new(base => 'CustomNamed');
    my $tm = ExtUtils::XSpp::Typemap::simple->new(type => $t, name => 'custom_named_tm');
    ExtUtils::XSpp::Typemap::add_typemap_for_type($t, $tm);
    ExtUtils::XSpp::Typemap::reset_typemaps();

    my $t2 = ExtUtils::XSpp::Node::Type->new(base => 'Other');
    eval { ExtUtils::XSpp::Typemap::create('custom_named_tm', type => $t2) };
    TODO: {
        local $TODO = 'Bug 14: reset_typemaps does not clear %TypemapsByName';
        like($@, qr/\S/, 'create() cannot instantiate named typemap after reset_typemaps()');
    }
}

# 15. Class-header %any tag invokes class tag plugins
{
    my $res = eval {
        open local *STDERR, '>', \my $err;
        gen(<<'XSP');
%module{Foo};
%loadplugin{TestNewNodesPlugin};
class Foo %MyComment {
    void m();
};
XSP
    };
    my $out = ($res || {})->{'-'} || '';
    TODO: {
        local $TODO = 'Bug 15: class-header %any tags are silently ignored';
        like($out, qr{// class Foo}, 'class-header %MyComment invokes class tag plugin');
    }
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
    TODO: {
        local $TODO = 'Bug 16: Member %get/%set bypasses call_function_code/call_parameter_code';
        like($out, qr/RETVAL = new Bar\(\s*THIS->member\s*\)/, 'reference member getter uses call_function_code');
        like($out, qr/THIS->member = \*\(\s*value\s*\)/, 'reference member setter uses call_parameter_code');
    }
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
    TODO: {
        local $TODO = 'Bug 17: Function::print crashes calling to_string on undef';
        like($@, qr/No current module/, 'dies with clear missing %module message');
    }
}

# 18. get_lex_mode returns top of stack [-1]
{
    my $p = ExtUtils::XSpp::Grammar->new;
    ExtUtils::XSpp::Grammar::push_lex_mode($p, 'outer');
    ExtUtils::XSpp::Grammar::push_lex_mode($p, 'inner');
    TODO: {
        local $TODO = 'Bug 18: get_lex_mode reads [0] instead of [-1]';
        is(ExtUtils::XSpp::Grammar::get_lex_mode($p), 'inner', 'get_lex_mode returns top of stack');
    }
}

# 19. Parser::get_errors returns error list after parse error
{
    my $p = ExtUtils::XSpp::Parser->new(string => "invalid ;;; syntax\n");
    {
        open local *STDERR, '>', \my $err;
        $p->parse;
    }
    my @errors = eval { $p->get_errors };
    TODO: {
        local $TODO = 'Bug 19: Parser::get_errors always returns empty or dies';
        is($@, '', 'get_errors does not die');
        ok(scalar(@errors) > 0, 'get_errors returns recorded parse errors');
    }
}

# 20. Parser::load_plugin preserves compilation error in ExtUtils::XSpp::Plugin::$pkg
{
    my $dir = File::Temp::tempdir(CLEANUP => 1);
    my $pdir = File::Spec->catdir($dir, 'ExtUtils', 'XSpp', 'Plugin');
    File::Path::mkpath($pdir);
    my $pfile = File::Spec->catfile($pdir, 'BrokenCompileTest.pm');
    open my $fh, '>', $pfile or die $!;
    print $fh "package ExtUtils::XSpp::Plugin::BrokenCompileTest;\nBEGIN { die 'BOOM_COMPILE_ERROR'; }\n1;\n";
    close $fh;

    local @INC = ($dir, @INC);
    my $p = ExtUtils::XSpp::Parser->new(string => '');
    eval { $p->load_plugin('BrokenCompileTest') };
    TODO: {
        local $TODO = 'Bug 20: load_plugin masks compilation error with second require';
        like($@, qr/BOOM_COMPILE_ERROR/, 'preserves compilation error from Plugin namespace');
    }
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
    TODO: {
        local $TODO = 'Bug 21: long double cannot be parsed in XSP.yp';
        ok(!$@ && defined $out, 'long double parses cleanly');
        like($out || '', qr/long double\s+ld_id\(\s*long double x\s*\)/, 'long double emitted');
    }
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
    TODO: {
        local $TODO = 'Bug 22: arg_typemap(-1) does not check $index >= 0';
        like($@, qr/Invalid index/, 'arg_typemap(-1) dies with Invalid index');
    }

    my $m = ExtUtils::XSpp::Node::Member->new(
        cpp_name => 'x',
        type     => ExtUtils::XSpp::Node::Type->new(base => 'int'),
    );
    eval { $m->_setter };
    TODO: {
        local $TODO = 'Bug 22: Member::_setter error says getter instead of setter';
        like($@, qr/setter/, 'Member::_setter error mentions setter');
    }
}
