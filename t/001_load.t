#!/usr/bin/perl -w

use strict;
use warnings;
use if -d 'blib' => 'blib';
use Test::More;

my @modules = qw(
    ExtUtils::XSpp
    ExtUtils::XSpp::Cmd
    ExtUtils::XSpp::Driver
    ExtUtils::XSpp::Exception
    ExtUtils::XSpp::Exception::code
    ExtUtils::XSpp::Exception::object
    ExtUtils::XSpp::Exception::perlcode
    ExtUtils::XSpp::Exception::simple
    ExtUtils::XSpp::Exception::stdmessage
    ExtUtils::XSpp::Exception::unknown
    ExtUtils::XSpp::Grammar
    ExtUtils::XSpp::Lexer
    ExtUtils::XSpp::Node
    ExtUtils::XSpp::Node::Access
    ExtUtils::XSpp::Node::Argument
    ExtUtils::XSpp::Node::Class
    ExtUtils::XSpp::Node::Comment
    ExtUtils::XSpp::Node::Constructor
    ExtUtils::XSpp::Node::Destructor
    ExtUtils::XSpp::Node::Enum
    ExtUtils::XSpp::Node::EnumValue
    ExtUtils::XSpp::Node::File
    ExtUtils::XSpp::Node::Function
    ExtUtils::XSpp::Node::Member
    ExtUtils::XSpp::Node::Method
    ExtUtils::XSpp::Node::Module
    ExtUtils::XSpp::Node::Package
    ExtUtils::XSpp::Node::PercAny
    ExtUtils::XSpp::Node::Preprocessor
    ExtUtils::XSpp::Node::Raw
    ExtUtils::XSpp::Node::Type
    ExtUtils::XSpp::Parser
    ExtUtils::XSpp::Plugin::feature::default_xs_typemap
    ExtUtils::XSpp::Typemap
    ExtUtils::XSpp::Typemap::parsed
    ExtUtils::XSpp::Typemap::reference
    ExtUtils::XSpp::Typemap::simple
    ExtUtils::XSpp::Typemap::wrapper
);

plan tests => scalar(@modules) + 2;

foreach my $mod (@modules) {
    use_ok($mod);
}

# Check for load-time warnings (e.g. duplicate sub redefinitions) under perl -w
{
    require IPC::Open3;
    require File::Temp;
    my $lib_dir = -d 'blib' ? 'blib/lib' : 'lib';
    my $code = join '; ', map { "require $_" } @modules;
    my $err_tmp = File::Temp->new();
    my $pid = IPC::Open3::open3(
        undef, my $out_fh, '>&' . fileno($err_tmp),
        $^X, '-w', "-I$lib_dir", '-e', "$code; print 'LOAD_OK'"
    );
    my $out = do { local $/; <$out_fh> };
    waitpid($pid, 0);
    seek $err_tmp, 0, 0;
    my $stderr = do { local $/; <$err_tmp> };
    is($out, 'LOAD_OK', 'All modules load under perl -w');
    is($stderr, '', 'All modules load under perl -w without warnings');
}
