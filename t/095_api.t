#!/usr/bin/perl -w

use strict;
use warnings;
use if -d 'blib' => 'blib';
use Test::More tests => 35;
use File::Spec ();
use File::Temp ();

use ExtUtils::XSpp::Cmd;
use ExtUtils::XSpp::Parser;
use ExtUtils::XSpp::Exception;
use ExtUtils::XSpp::Node::Class;
use ExtUtils::XSpp::Node::Constructor;
use ExtUtils::XSpp::Node::Destructor;
use ExtUtils::XSpp::Node::Function;
use ExtUtils::XSpp::Node::Method;
use ExtUtils::XSpp::Node::Type;
use ExtUtils::XSpp::Node::Argument;
use ExtUtils::XSpp::Typemap::simple;
use ExtUtils::XSpp::Typemap::wrapper;

# Parser::parse_type
{
    my $t = ExtUtils::XSpp::Parser->parse_type('const int*');
    isa_ok($t, 'ExtUtils::XSpp::Node::Type', 'parse_type returns Type node');
    is($t->base_type, 'int', 'parse_type base_type');
    ok($t->is_const, 'parse_type is_const');
    is($t->is_pointer, 1, 'parse_type is_pointer');
}

# Node::Type API
{
    my $t1 = ExtUtils::XSpp::Node::Type->new(base => 'long int');
    is($t1->base_type, 'long', 'long int normalizes to long');
    is($t1->print, 'long', 'Type::print');

    my $void = ExtUtils::XSpp::Node::Type->new(base => 'void');
    ok($void->is_void, 'void is_void');
    my $void_ptr = ExtUtils::XSpp::Node::Type->new(base => 'void', pointer => 1);
    ok(!$void_ptr->is_void, 'void* is not is_void');

    my $tmpl = ExtUtils::XSpp::Node::Type->new(
        base          => 'std::vector',
        template_args => [$t1],
    );
    my $clone = $tmpl->clone;
    ok($tmpl->equals($clone), 'cloned template type equals original');
    isnt($tmpl->template_args->[0], $clone->template_args->[0],
        'clone deep-copies template_args');
}

# Node::Argument API
{
    my $int_t = ExtUtils::XSpp::Node::Type->new(base => 'int');
    my $arg = ExtUtils::XSpp::Node::Argument->new(
        type    => $int_t,
        name    => 'count',
        default => 5,
    );
    ok($arg->has_default, 'has_default true for 5');
    is($arg->print, 'int count = 5', 'Argument::print with default');
    ok(!$arg->uses_length, 'normal arg does not use length');
    is($arg->implementation_name, 'count', 'normal arg implementation_name');

    my $len_arg = ExtUtils::XSpp::Node::Argument->new(
        type => $int_t,
        name => 'length(buf)',
    );
    ok($len_arg->uses_length, 'uses_length true');
    is($len_arg->implementation_name, 'XSauto_length_of_buf',
        'length arg implementation_name');
    is($len_arg->fix_name_in_code('foo(length(buf))'),
        'foo(XSauto_length_of_buf)', 'fix_name_in_code replaces length(buf)');
}

# Typemap::wrapper API (delegated methods that currently work)
{
    my $int_t = ExtUtils::XSpp::Node::Type->new(base => 'int');
    my $tm = ExtUtils::XSpp::Typemap::simple->new(
        type    => $int_t,
        name    => 'my_int',
        xs_type => 'T_IV',
    );
    my $w = ExtUtils::XSpp::Typemap::wrapper->new(typemap => $tm);
    is($w->typemap, $tm, 'wrapper->typemap');
    ok($w->type->equals($int_t), 'wrapper->type');
    is($w->cpp_type, 'int', 'wrapper->cpp_type');
    is($w->output_code, undef, 'wrapper->output_code');
}

# Exception::reset_exceptions
{
    ExtUtils::XSpp::Exception::reset_exceptions();
    my $e = ExtUtils::XSpp::Exception::simple->new(
        name => 'tmp_exc',
        type => ExtUtils::XSpp::Node::Type->new(base => 'TmpExc'),
    );
    ExtUtils::XSpp::Exception->add_exception($e);
    is(ExtUtils::XSpp::Exception->get_exception_for_name('tmp_exc'), $e,
        'registered exception is retrievable');
    ExtUtils::XSpp::Exception::reset_exceptions();
    eval { ExtUtils::XSpp::Exception->get_exception_for_name('tmp_exc') };
    like($@, qr/No Exception with the name tmp_exc/,
        'reset_exceptions clears registry');
}

# Node::Class::reset_classes
{
    ExtUtils::XSpp::Node::Class::reset_classes();
    my $m = ExtUtils::XSpp::Node::Method->new(
        cpp_name => 'f',
        ret_type => ExtUtils::XSpp::Node::Type->new(base => 'void'),
    );
    my $base = ExtUtils::XSpp::Node::Class->new(
        cpp_name  => 'ResetBase',
        perl_name => 'PerlResetBase',
        methods   => [$m],
    );
    my $stub1 = ExtUtils::XSpp::Node::Class->new(cpp_name => 'ResetBase');
    my $d1 = ExtUtils::XSpp::Node::Class->new(
        cpp_name     => 'ResetDerived1',
        base_classes => [$stub1],
    );
    is($d1->base_classes->[0]->perl_name, 'PerlResetBase',
        'base class resolved from class registry');

    ExtUtils::XSpp::Node::Class::reset_classes();
    my $stub2 = ExtUtils::XSpp::Node::Class->new(cpp_name => 'ResetBase');
    my $d2 = ExtUtils::XSpp::Node::Class->new(
        cpp_name     => 'ResetDerived2',
        base_classes => [$stub2],
    );
    is($d2->base_classes->[0]->perl_name, 'ResetBase',
        'reset_classes clears class registry');
}

# ExtUtils::XSpp::Cmd::xspp
{
    # Unknown option returns non-zero
    {
        local @ARGV = ('--no-such-option');
        my $warn = '';
        local $SIG{__WARN__} = sub { $warn .= join('', @_) };
        my $rc = ExtUtils::XSpp::Cmd::xspp();
        is($rc, 1, 'Cmd::xspp returns 1 on invalid option');
    }

    # Missing filename returns non-zero with usage warning
    {
        local @ARGV = ();
        my $warn = '';
        local $SIG{__WARN__} = sub { $warn .= join('', @_) };
        my $rc = ExtUtils::XSpp::Cmd::xspp();
        is($rc, 1, 'Cmd::xspp returns 1 when filename is missing');
        like($warn, qr/Usage:/, 'Cmd::xspp warns with usage on missing file');
    }

    # Valid .xsp file returns 0 and emits XS to STDOUT
    {
        my $dir = File::Temp::tempdir(CLEANUP => 1);
        my $file = File::Spec->catfile($dir, 'cmd_test.xsp');
        open my $fh, '>', $file or die "open '$file': $!";
        print $fh "%module{CmdTest};\n%package{CmdTest};\nint id(int x);\n";
        close $fh;

        ExtUtils::XSpp::Typemap::reset_typemaps();
        local @ARGV = ($file);
        open my $out_fh, '>', \my $out or die $!;
        my $rc;
        {
            local *STDOUT = $out_fh;
            $rc = ExtUtils::XSpp::Cmd::xspp();
        }
        is($rc, 0, 'Cmd::xspp returns 0 on valid input file');
        like($out, qr/MODULE=CmdTest PACKAGE=CmdTest/,
            'Cmd::xspp writes generated XS to STDOUT');
    }
}

# print_declaration on Function, Method, Constructor, Destructor
{
    my $int_t = ExtUtils::XSpp::Node::Type->new(base => 'int');
    my $arg = ExtUtils::XSpp::Node::Argument->new(
        type    => $int_t,
        name    => 'x',
        default => 0,
    );

    my $fn = ExtUtils::XSpp::Node::Function->new(
        cpp_name  => 'free_fn',
        ret_type  => $int_t,
        arguments => [$arg],
    );
    is($fn->print_declaration, 'int free_fn( int x = 0)',
        'Function::print_declaration works without const method');

    my $m = ExtUtils::XSpp::Node::Method->new(
        cpp_name  => 'meth',
        ret_type  => $int_t,
        arguments => [$arg],
    );
    is($m->print_declaration, 'int meth( int x = 0)',
        'Method::print_declaration (non-const)');

    my $cm = ExtUtils::XSpp::Node::Method->new(
        cpp_name  => 'cmeth',
        ret_type  => $int_t,
        arguments => [$arg],
        const     => 1,
    );
    is($cm->print_declaration, 'int cmeth( int x = 0) const',
        'Method::print_declaration (const)');

    my $ctor = ExtUtils::XSpp::Node::Constructor->new(
        cpp_name  => 'MyClass',
        arguments => [$arg],
    );
    is($ctor->print_declaration, 'MyClass( int x = 0)',
        'Constructor::print_declaration omits return type');

    my $dtor = ExtUtils::XSpp::Node::Destructor->new(
        cpp_name => 'MyClass',
    );
    is($dtor->print_declaration, '~MyClass( )',
        'Destructor::print_declaration emits ~Class( )');
}
