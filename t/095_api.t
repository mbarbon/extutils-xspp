#!/usr/bin/perl -w

use strict;
use warnings;
use if -d 'blib' => 'blib';
use Test::More tests => 21;

use ExtUtils::XSpp::Parser;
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
