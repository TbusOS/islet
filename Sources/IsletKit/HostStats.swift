import Foundation
import NIOCore

// MARK: - Stats helper on the host (step 2: real data for cards and title bars, quota)

/// A small perl script that runs on the host, one request and one reply at a time over an exec channel on the existing SSH connection.
/// Why perl: macOS ships `/usr/bin/perl` with JSON::PP, so nothing has to be installed on the host;
/// `/usr/bin/python3` needs the command line tools first. The script travels as base64 in the command line; no file is written on the host.
///
/// Data sources (DESIGN.md §17):
/// - `~/.claude/sessions/<pid>.json`: written by Claude Code itself, pid → session ID → transcript file
/// - transcript `~/.claude/projects/<directory>/<session ID>.jsonl`: only the model, usage, effort and
///   the last tool call or last line of text; the first read searches backwards from the end, later ones read only the added bytes
/// - `~/.claude/cache/model-catalog/*-cc.json`: model display names and context limits
/// - `claude -p /usage --no-session-persistence`: quota (E13: calls no model, uses no quota, takes about 1.3 seconds).
///   Run through `hc exec`: in a session logged in over SSH, claude can't read its credentials from the Keychain
public enum HostStatsScript {
    // l10n-ignore: perl script run on the host; its Chinese text is script comments
    public static let perl = #"""
use strict;
use warnings;
use JSON::PP;
use Time::HiRes qw(time);
use POSIX ();

# islet 的读数助手：跑在主机上，经 SSH exec 通道一问一答，每行一个请求、一行 JSON 回复。
#   <id> stat [all] <pid>,<pid>...   每个 Claude Code 进程的模型、思考强度、上下文用量、最近一行
#   <id> usage                       经 hc exec 跑一次 `claude -p /usage`，只回「Current …」那几行
#   <id> auth                        经同一条路跑 `claude auth status`（不花额度的自检）
#   <id> dirs                        最近用过的目录（第 3 步：新建会话）
#   <id> complete <hex 路径前缀>      路径补全：这一层里以它开头的目录
#   <id> convs <hex 目录>             这个目录下以前的对话（接着以前的对话）
#   <id> hasconv <hex 目录> <对话号>   这段对话有没有记录（一句没说就退出的会话没有，接不上）
#   <id> models                       模型目录里能快速选的模型和思考强度
#   <id> ping
# 只读：~/.claude/sessions/<pid>.json、~/.claude/projects/*/<会话>.jsonl 的新增部分、
# ~/.claude/cache/model-catalog/*-cc.json、~/.claude.json（只取 projects 里的 hasTrustDialogAccepted）、
# 目录列表和 .git/HEAD。不写任何文件，不留日志。
$| = 1;
use Cwd ();
my $J = JSON::PP->new->utf8->canonical;
my $H = $ENV{HOME} // '';
my $claude = $ARGV[0] // '';
my $hc = $ARGV[1] // '';
my (%scan, %sent);
my ($catKey, %cat) = ('');

sub slurp {
    my ($p, $max) = @_;
    open my $fh, '<:raw', $p or return;
    local $/;
    my $s = <$fh>;
    close $fh;
    return if defined $max && length($s // '') > $max;
    return $s;
}

sub catalog {
    my @f = glob("$H/.claude/cache/model-catalog/*-cc.json");
    return unless @f;
    my ($best, $bm) = ('', -1);
    for (@f) { my $m = (stat $_)[9] // 0; ($best, $bm) = ($_, $m) if $m > $bm }
    my $key = "$best:$bm";
    return if $key eq $catKey;
    $catKey = $key;
    %cat = ();
    my $d = eval { $J->decode(slurp($best, 4_000_000) // '') } or return;
    for my $x (@{ $d->{catalog}{config}{models} || [] }) {
        next unless ref $x eq 'HASH' && $x->{id};
        $cat{ $x->{id} } = [ $x->{name} // '', ($x->{runtime} || {})->{max_input_tokens} // 0 ];
    }
}

# 自动压缩窗口：用户在 ~/.claude/settings.json 里写了数字就用它；没写（auto）时由 App 按模型推
my ($acwKey, $acw) = ('', undef);
sub auto_compact_window {
    my $f = "$H/.claude/settings.json";
    my $m = (stat $f)[9] // 0;
    return $acw if "$m" eq $acwKey;
    $acwKey = "$m";
    $acw = undef;
    my $d = eval { $J->decode(slurp($f, 1_000_000) // '') };
    my $v = ref $d eq 'HASH' ? $d->{autoCompactWindow} : undef;
    $acw = $v + 0 if defined $v && !ref $v && $v =~ /^\d+$/ && $v >= 100000;
    return $acw;
}

sub oneline {
    my ($s, $n) = @_;
    return '' unless defined $s && !ref $s;
    $s =~ s/[\x00-\x1f\x7f]+/ /g;
    $s =~ s/^\s+|\s+$//g;
    $n //= 160;
    $s = substr($s, 0, $n - 1) . "\x{2026}" if length($s) > $n;
    return $s;
}

sub tool_target {
    my ($name, $in) = @_;
    return '' unless ref $in eq 'HASH';
    if ($name eq 'Bash') {
        my $c = $in->{command} // '';
        $c =~ s/\n.*//s;
        return oneline($c);
    }
    for my $k (qw(file_path notebook_path path pattern url query description skill)) {
        return oneline($in->{$k}) if defined $in->{$k} && !ref $in->{$k} && length $in->{$k};
    }
    return '';
}

sub take_record {
    my ($c, $line) = @_;
    my $isA = index($line, '"type":"assistant"') >= 0;
    my $isU = index($line, '"type":"user"') >= 0;
    my $isP = index($line, '"type":"permission-mode"') >= 0;
    return unless $isA || $isU || $isP;
    my $d = eval { $J->decode($line) } or return;
    my $t = $d->{type} // '';
    if ($t eq 'permission-mode') { $c->{pm} = $d->{permissionMode} // $c->{pm}; return }
    return if $d->{isSidechain};
    $c->{br} = $d->{gitBranch} if defined $d->{gitBranch} && length $d->{gitBranch};
    my $m = $d->{message};
    return unless ref $m eq 'HASH';
    if ($t eq 'user') {
        # 人发的新一句（不是工具结果、不是系统塞进来的）：上一轮的最近一行作废
        return if $d->{isMeta};
        my $ct = $m->{content};
        my $human = !ref $ct;
        if (ref $ct eq 'ARRAY') { $human = !grep { ref $_ eq 'HASH' && ($_->{type} // '') eq 'tool_result' } @$ct }
        if ($human) { $c->{last} = ''; $c->{tool} = ''; $c->{tg} = ''; $c->{tx} = ''; $c->{ut} = $d->{timestamp} // '' }
        return;
    }
    return unless $t eq 'assistant';
    my $model = $m->{model} // '';
    return if $model eq '' || $model =~ /^</;   # <synthetic>：本机生成的错误提示，不是模型回复
    my $u = $m->{usage};
    if (ref $u eq 'HASH') {
        my $in = ($u->{input_tokens} // 0) + ($u->{cache_creation_input_tokens} // 0) + ($u->{cache_read_input_tokens} // 0);
        if ($in > 0) { $c->{in} = $in; $c->{out} = $u->{output_tokens} // 0 }
    }
    $c->{m} = $model;
    my $e = $d->{effort} // $d->{perTurnEffort};
    $c->{e} = $e if defined $e && !ref $e;
    $c->{at} = $d->{timestamp} // $c->{at};
    for my $b (@{ ref $m->{content} eq 'ARRAY' ? $m->{content} : [] }) {
        next unless ref $b eq 'HASH';
        my $bt = $b->{type} // '';
        if ($bt eq 'tool_use') {
            $c->{last} = 'tool';
            $c->{tool} = oneline($b->{name}, 40);
            $c->{tg} = tool_target($b->{name} // '', $b->{input});
        } elsif ($bt eq 'text') {
            my @l = grep { /\S/ } split /\n/, ($b->{text} // '');
            next unless @l;
            $c->{last} = 'text';
            $c->{tx} = oneline($l[-1]);
        }
    }
}

# 对话记录只追加不改写：第一次从尾部往前找到最近一条回复，以后只读新增的字节
sub scan_file {
    my ($p) = @_;
    my @st = stat $p or return;
    my $size = $st[7];
    my $c = $scan{$p};
    if (!$c || $size < $c->{off}) { $c = $scan{$p} = { off => 0, path => $p } }
    return $c if $size == $c->{off};
    open my $fh, '<:raw', $p or return $c;
    if ($c->{off} == 0 && $size > 0) {
        my $win = 512 * 1024;
        while (1) {
            my $start = $size > $win ? $size - $win : 0;
            my %t = (off => 0, path => $p);
            my $end = read_range($fh, $start, $size, \%t, $start > 0);
            if (defined $t{m} || $start == 0 || $win >= 64 * 1024 * 1024) {
                %$c = %t;
                $c->{off} = $end;
                last;
            }
            $win *= 4;
        }
    } else {
        $c->{off} = read_range($fh, $c->{off}, $size, $c, 0);
    }
    close $fh;
    return $c;
}

# 读 [from, to) 里完整的行，返回读到的最后一个换行之后的位置
sub read_range {
    my ($fh, $from, $to, $c, $skipFirst) = @_;
    seek $fh, $from, 0;
    my $pos = $from;
    my $buf = '';
    my $first = $skipFirst;
    while ($pos < $to) {
        my $n = read $fh, my $chunk, ($to - $pos > 1_048_576 ? 1_048_576 : $to - $pos);
        last unless $n;
        $pos += $n;
        $buf .= $chunk;
        while ((my $nl = index($buf, "\n")) >= 0) {
            my $line = substr($buf, 0, $nl + 1, '');
            if ($first) { $first = 0; next }   # 从中间开始读，第一行不完整
            chomp $line;
            take_record($c, $line);
        }
    }
    return $pos - length($buf);
}

sub stat_one {
    my ($pid) = @_;
    my %o = (p => $pid + 0);
    my $sj = slurp("$H/.claude/sessions/$pid.json", 1_000_000);
    my $s = defined $sj ? eval { $J->decode($sj) } : undef;
    unless (ref $s eq 'HASH' && ($s->{sessionId} // '') =~ /^[0-9A-Za-z-]{8,64}$/) {
        $o{err} = defined $sj ? 'session-json' : 'no-session';
        return \%o;
    }
    my $sid = $s->{sessionId};
    $o{sid} = $sid;
    $o{st} = $s->{status} if defined $s->{status} && !ref $s->{status};
    (my $dir = $s->{cwd} // '') =~ s/[^A-Za-z0-9]/-/g;
    my $p = "$H/.claude/projects/$dir/$sid.jsonl";
    unless (-f $p) { my @g = glob("$H/.claude/projects/*/$sid.jsonl"); $p = $g[0] }
    unless (defined $p && -f $p) { $o{err} = 'no-transcript'; return \%o }
    my $c = scan_file($p) or do { $o{err} = 'read'; return \%o };
    for my $k (qw(m e in out at last tool tg tx pm br ut)) { $o{$k} = $c->{$k} if defined $c->{$k} }
    if (defined $o{m}) {
        catalog();
        my $x = $cat{ $o{m} };
        if ($x) { $o{mn} = $x->[0] if length $x->[0]; $o{max} = $x->[1] + 0 if $x->[1] }
    }
    my $w = auto_compact_window();
    $o{acw} = $w if defined $w;
    return \%o;
}

# 第 4 步：「复制最后一条回复」。读这个会话对话记录尾部 4 MB，取最后一条带文字的模型回复的全文
# （同一条回复的几段文字分在几行里、message.id 相同，按 id 拼起来）
sub last_reply {
    my ($pid) = @_;
    my $sj = slurp("$H/.claude/sessions/$pid.json", 1_000_000);
    my $s = defined $sj ? eval { $J->decode($sj) } : undef;
    return { err => 'no-session' } unless ref $s eq 'HASH' && ($s->{sessionId} // '') =~ /^[0-9A-Za-z-]{8,64}$/;
    my $sid = $s->{sessionId};
    (my $dir = $s->{cwd} // '') =~ s/[^A-Za-z0-9]/-/g;
    my $p = "$H/.claude/projects/$dir/$sid.jsonl";
    unless (-f $p) { my @g = glob("$H/.claude/projects/*/$sid.jsonl"); $p = $g[0] }
    return { err => 'no-transcript' } unless defined $p && -f $p;
    my $size = (stat $p)[7] // 0;
    open my $fh, '<:raw', $p or return { err => 'read' };
    my $start = $size > 4_194_304 ? $size - 4_194_304 : 0;
    seek $fh, $start, 0;
    my $skip = $start > 0;
    my ($id, $text, $at) = ('', '', '');
    while (my $l = <$fh>) {
        if ($skip) { $skip = 0; next }
        next if index($l, '"type":"assistant"') < 0 || index($l, '"text"') < 0;
        my $d = eval { $J->decode($l) } or next;
        next if ($d->{type} // '') ne 'assistant' || $d->{isSidechain};
        my $m = $d->{message};
        next unless ref $m eq 'HASH' && ref $m->{content} eq 'ARRAY';
        next if ($m->{model} // '') =~ /^</;
        my @t = map { $_->{text} } grep { ref $_ eq 'HASH' && ($_->{type} // '') eq 'text' && defined $_->{text} && length $_->{text} } @{ $m->{content} };
        next unless @t;
        my $mid = $m->{id} // $d->{uuid} // '';
        if ($mid ne '' && $mid eq $id) { $text .= "\n\n" . join("\n\n", @t) }
        else { ($id, $text) = ($mid, join("\n\n", @t)) }
        $at = $d->{timestamp} // $at;
    }
    close $fh;
    return { err => 'none' } unless length $text;
    return { text => $text, at => $at };
}

# 在主机上跑一个程序，最多等 $secs 秒，返回 (输出, 退出码, 是否超时)
sub run_prog {
    my ($secs, @argv) = @_;
    my $pid = open(my $fh, '-|');
    return ('', -1, 0) unless defined $pid;
    if (!$pid) {
        chdir '/tmp';
        open STDIN, '<', '/dev/null';
        open STDERR, '>', '/dev/null';
        { no warnings 'exec'; exec @argv; }
        POSIX::_exit(127);
    }
    my $out = '';
    my $ok = eval {
        local $SIG{ALRM} = sub { die "timeout\n" };
        alarm $secs;
        local $/;
        $out = <$fh> // '';
        alarm 0;
        1;
    };
    kill 'TERM', $pid unless $ok;
    close $fh;
    return ($out, $? >> 8, !$ok);
}

# claude 要经 hc 的 exec 跑：SSH 登录的会话读不到钥匙串里的登录凭据，claude 会说没登录
# （实测：SSH 里 `claude auth status` 是 loggedIn false，经 `hc exec` 是 true）。hc 的核心进程能读到
sub claude_argv {
    my ($secs, @args) = @_;
    my $bin = (length $claude && -x $claude) ? $claude : "$H/.local/bin/claude";
    return unless -x $bin;
    return ($bin, @args) unless length $hc && -x $hc;
    return ($hc, 'exec', '--cwd', '/tmp', '--timeout', $secs, $bin, @args);
}

sub run_usage {
    my $t0 = time;
    my @argv = claude_argv(45, '-p', '/usage', '--no-session-persistence') or return { err => 'no-claude' };
    my ($out, $code, $timedOut) = run_prog(50, @argv);
    my @lines = grep { /^\s*Current /i } split /\n/, $out;
    s/^\s+|\s+$//g for @lines;
    my %r = (lines => \@lines, code => $code, ms => int((time - $t0) * 1000), via => ($argv[0] eq $hc ? 'hc' : 'direct'));
    $r{err} = 'timeout' if $timedOut;
    # 没有「Current」行时带回第一行原话（比如没登录），方便界面说清楚
    $r{first} = oneline((grep { /\S/ } split /\n/, $out)[0] // '', 160) unless @lines;
    return \%r;
}

# 不花额度的自检：经同一条路跑 `claude auth status`，看登录状态
sub run_auth {
    my $t0 = time;
    my @argv = claude_argv(20, 'auth', 'status') or return { err => 'no-claude' };
    my ($out, $code) = run_prog(25, @argv);
    my $d = eval { $J->decode($out) };
    return { loggedIn => (ref $d eq 'HASH' && $d->{loggedIn} ? 1 : 0), code => $code,
             ms => int((time - $t0) * 1000), via => ($argv[0] eq $hc ? 'hc' : 'direct') };
}

# ---- 第 3 步：新建会话用（全部只读） ----

sub hexarg {
    my $h = shift // '';
    return '' unless $h =~ /^(?:[0-9a-fA-F]{2})*$/;
    return pack('H*', $h);
}

sub dec { my $s = shift; utf8::decode($s); return $s }

# 对话记录前 512 KB 里第一个 cwd
sub file_cwd {
    my ($p) = @_;
    open my $fh, '<:raw', $p or return;
    my $read = 0;
    while (my $l = <$fh>) {
        $read += length $l;
        last if $read > 512 * 1024;
        next if index($l, '"cwd":"') < 0;
        my $d = eval { $J->decode($l) };
        if (ref $d eq 'HASH' && defined $d->{cwd} && !ref $d->{cwd} && length $d->{cwd}) { close $fh; return $d->{cwd} }
    }
    close $fh;
    return;
}

# ~/.claude.json 里每个项目的 hasTrustDialogAccepted（只读，按修改时间缓存）
my ($cjKey, $cjProj) = ('', {});
sub claude_projects {
    my $f = "$H/.claude.json";
    my $m = (stat $f)[9] // 0;
    return $cjProj if "$m" eq $cjKey;
    $cjKey = "$m";
    $cjProj = {};
    my $d = eval { $J->decode(slurp($f, 50_000_000) // '') };
    if (ref $d eq 'HASH' && ref $d->{projects} eq 'HASH') {
        for my $k (keys %{ $d->{projects} }) {
            my $v = $d->{projects}{$k};
            $cjProj->{$k} = (ref $v eq 'HASH' && $v->{hasTrustDialogAccepted}) ? 1 : 0;
        }
    }
    return $cjProj;
}

# 这个目录信任过没有：它或上层目录在 ~/.claude.json 里记着 hasTrustDialogAccepted（键是真实路径，/tmp 记成 /private/tmp）
sub trusted {
    my ($b) = @_;
    my $real = Cwd::abs_path($b) // $b;
    my $s = dec($real);
    my $p = claude_projects();
    while (length $s) {
        return 1 if $p->{$s};
        last if $s eq '/';
        $s =~ s{/[^/]*$}{};
        $s = '/' if $s eq '';
    }
    return 0;
}

# git 仓库和分支：往上找 .git（目录或 worktree 的 gitdir 文件），读 HEAD
sub git_branch {
    my ($dir) = @_;
    my $d = $dir;
    for (1 .. 40) {
        my $g = "$d/.git";
        my $head;
        if (-d $g) {
            $head = slurp("$g/HEAD", 4096) // '';
        } elsif (-f $g) {
            my $t = slurp($g, 4096) // '';
            if ($t =~ /^gitdir:\s*(\S+)/) {
                my $gd = $1;
                $gd = "$d/$gd" unless $gd =~ m{^/};
                $head = slurp("$gd/HEAD", 4096) // '';
            }
        }
        if (defined $head) {
            return dec($1) if $head =~ m{^ref: refs/heads/(\S+)};
            return substr($head, 0, 7) if $head =~ /^[0-9a-f]{7}/;
            return '';
        }
        last if $d eq '/' || $d eq '';
        $d =~ s{/[^/]*$}{};
        $d = '/' if $d eq '';
    }
    return;
}

sub dirinfo {
    my ($b) = @_;
    my %o = (p => dec($b));
    my $br = git_branch($b);
    if (defined $br) { $o{git} = 1; $o{br} = $br }
    $o{tr} = trusted($b);
    return \%o;
}

# 最近用过的目录：~/.claude/projects 下每个目录最新的对话记录，取里面记的 cwd
sub recent_dirs {
    my @cand;
    for my $d (glob("$H/.claude/projects/*")) {
        next unless -d $d;
        opendir(my $dh, $d) or next;
        my ($best, $bm, $n) = ('', -1, 0);
        for my $f (readdir $dh) {
            next unless $f =~ /\.jsonl$/;
            $n++;
            my $m = (stat "$d/$f")[9] // 0;
            ($best, $bm) = ("$d/$f", $m) if $m > $bm;
        }
        closedir $dh;
        push @cand, [$best, $bm, $n] if $n;
    }
    my (@out, %seen);
    for my $c (sort { $b->[1] <=> $a->[1] } @cand) {
        last if @out >= 40;
        my $cwd = file_cwd($c->[0]) // next;
        next if $seen{$cwd}++;
        my $b = $cwd;
        utf8::encode($b);
        next unless -d $b;
        my $o = dirinfo($b);
        $o->{t} = $c->[1] + 0;
        $o->{n} = $c->[2] + 0;
        push @out, $o;
    }
    return \@out;
}

# 路径补全：~ 展开成家目录；列出这一层里以最后一段开头的目录（不分大小写，点开头的只在输入了点时列）
sub complete_path {
    my ($in) = @_;
    my $s = $in;
    $s =~ s{^~(?=/|$)}{$H};
    my %r = (items => [], more => 0);
    if ($s =~ m{^(.*/)([^/]*)$}) {
        my ($dir, $base) = ($1, $2);
        if (opendir(my $dh, $dir)) {
            my $lb = lc $base;
            my @e = sort { lc $a cmp lc $b } grep {
                $_ ne '.' && $_ ne '..' && index(lc $_, $lb) == 0 && ($base =~ /^\./ || $_ !~ /^\./) && -d "$dir$_"
            } readdir $dh;
            closedir $dh;
            $r{more} = @e > 50 ? @e - 50 : 0;
            $r{items} = [ map { dec("$dir$_") } @e[0 .. ($#e < 49 ? $#e : 49)] ];
        }
    }
    (my $exact = $s) =~ s{(?<=.)/+$}{};
    $r{dir} = dirinfo($exact) if length $exact && -d $exact;
    $r{home} = dec($H);
    return \%r;
}

# 一段对话的标题：尾部 512 KB 里最近的 custom-title / ai-title / last-prompt，没有就取开头第一句人话
sub conv_title {
    my ($p, $o) = @_;
    my $size = (stat $p)[7] // 0;
    open my $fh, '<:raw', $p or return;
    my $start = $size > 524288 ? $size - 524288 : 0;
    seek $fh, $start, 0;
    my $skip = $start > 0;
    while (my $l = <$fh>) {
        if ($skip) { $skip = 0; next }
        for ([ 'custom-title', 'customTitle', 'ct' ], [ 'ai-title', 'aiTitle', 'ai' ], [ 'last-prompt', 'lastPrompt', 'lp' ]) {
            next if index($l, qq{"type":"$_->[0]"}) < 0;
            my $d = eval { $J->decode($l) };
            $o->{ $_->[2] } = oneline($d->{ $_->[1] }, 80) if ref $d eq 'HASH' && defined $d->{ $_->[1] };
        }
    }
    unless ($o->{ct} || $o->{ai}) {
        seek $fh, 0, 0;
        my $read = 0;
        while (my $l = <$fh>) {
            $read += length $l;
            last if $read > 262144;
            next if index($l, '"type":"user"') < 0;
            my $d = eval { $J->decode($l) } or next;
            next if $d->{isMeta} || $d->{isSidechain};
            my $ct = ref $d->{message} eq 'HASH' ? $d->{message}{content} : undef;
            my $t = !ref $ct ? $ct
                : ref $ct eq 'ARRAY' ? join(' ', map { $_->{text} // '' } grep { ref $_ eq 'HASH' && ($_->{type} // '') eq 'text' } @$ct)
                : '';
            next unless defined $t && $t =~ /\S/;
            next if $t =~ /^\s*<(command|local-command|system)/;
            $o->{fp} = oneline($t, 80);
            last;
        }
    }
    close $fh;
}

# 这段对话在主机上有没有记录（接着聊之前查：一句没说就结束的会话没有记录，--resume 会报错退出）
sub hasconv {
    my ($cwd, $sid) = @_;
    return 0 unless defined $sid && $sid =~ /^[0-9A-Za-z-]{8,64}$/;
    my $real = Cwd::abs_path($cwd) // $cwd;
    for my $c ($cwd, $real) {
        (my $e = $c) =~ s/[^A-Za-z0-9]/-/g;
        return 1 if -f "$H/.claude/projects/$e/$sid.jsonl";
    }
    return 0;
}

# 这个目录下以前的对话（最近 20 段，按修改时间）
sub convs {
    my ($cwd) = @_;
    my $real = Cwd::abs_path($cwd) // $cwd;
    my (@dirs, %sd);
    for my $c ($cwd, $real) {
        (my $e = $c) =~ s/[^A-Za-z0-9]/-/g;
        my $d = "$H/.claude/projects/$e";
        push @dirs, $d unless $sd{$d}++;
    }
    my @f;
    for my $d (@dirs) {
        next unless -d $d;
        opendir(my $dh, $d) or next;
        push @f, map { "$d/$_" } grep { /^[0-9A-Za-z-]{8,64}\.jsonl$/ } readdir $dh;
        closedir $dh;
    }
    my %mt = map { $_ => ((stat $_)[9] // 0) } @f;
    @f = sort { $mt{$b} <=> $mt{$a} } @f;
    my @out;
    for my $p (@f[0 .. ($#f < 19 ? $#f : 19)]) {
        my ($sid) = $p =~ m{/([^/]+)\.jsonl$};
        my %o = (sid => $sid, t => $mt{$p} + 0, sz => ((stat $p)[7] // 0) + 0);
        conv_title($p, \%o);
        push @out, \%o;
    }
    return \@out;
}

# 模型目录里「快速选择」的那几个，和各自的思考强度
sub models {
    my @f = glob("$H/.claude/cache/model-catalog/*-cc.json");
    return [] unless @f;
    my ($best, $bm) = ('', -1);
    for (@f) { my $m = (stat $_)[9] // 0; ($best, $bm) = ($_, $m) if $m > $bm }
    my $d = eval { $J->decode(slurp($best, 4_000_000) // '') } or return [];
    my @out;
    for my $x (@{ $d->{catalog}{config}{models} || [] }) {
        next unless ref $x eq 'HASH' && $x->{id} && $x->{quick_select};
        my $th = ref $x->{thinking} eq 'HASH' ? $x->{thinking} : {};
        my @ef = map { $_->{id} } grep { ref $_ eq 'HASH' && $_->{id} } @{ $th->{effort_options} || [] };
        push @out, { id => $x->{id}, n => $x->{name} // $x->{id}, s => $x->{short_name} // '', ef => \@ef };
    }
    return \@out;
}

while (my $req = <STDIN>) {
    chomp $req;
    my ($id, $cmd, @a) = split ' ', $req;
    next unless defined $cmd;
    my $t0 = time;
    my %r = (id => $id + 0);
    my $ok = eval {
        if ($cmd eq 'stat') {
            my $all = @a && $a[0] eq 'all' ? shift @a : 0;
            my @items;
            for my $pid (grep { /^\d+$/ } split /,/, ($a[0] // '')) {
                my $o = stat_one($pid);
                my $enc = $J->encode($o);
                next if !$all && defined $sent{$pid} && $sent{$pid} eq $enc;
                $sent{$pid} = $enc;
                push @items, $o;
            }
            $r{items} = \@items;
        } elsif ($cmd eq 'usage') {
            $r{usage} = run_usage();
        } elsif ($cmd eq 'auth') {
            $r{auth} = run_auth();
        } elsif ($cmd eq 'dirs') {
            $r{res} = recent_dirs();
        } elsif ($cmd eq 'complete') {
            $r{res} = complete_path(hexarg($a[0]));
        } elsif ($cmd eq 'convs') {
            $r{res} = convs(hexarg($a[0]));
        } elsif ($cmd eq 'hasconv') {
            $r{res} = hasconv(hexarg($a[0]), $a[1]) ? 1 : 0;
        } elsif ($cmd eq 'models') {
            $r{res} = models();
        } elsif ($cmd eq 'lastreply') {
            $r{res} = last_reply(($a[0] // '') =~ /^(\d+)$/ ? $1 : 0);
        } elsif ($cmd eq 'ping') {
            $r{pong} = 1;
        } else {
            $r{err} = "unknown $cmd";
        }
        1;
    };
    $r{err} = oneline($@ // 'error', 200) unless $ok;
    $r{ms} = int((time - $t0) * 1000);
    print $J->encode(\%r), "\n";
}
"""#

    /// Command to run on the host. Arguments: path of claude (empty: the script uses ~/.local/bin/claude), path of hc (claude runs through `hc exec`)
    public static func command(claudePath: String, hcPath: String) -> String {
        let b64 = Data(perl.utf8).base64EncodedString()
        return "exec /usr/bin/perl -MMIME::Base64 -e '$_=shift;eval(decode_base64($_));die $@ if $@' \(b64) \(shellQuote(claudePath)) \(shellQuote(hcPath))"
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Stats of one Claude Code process (one item of `stat`). Missing fields are nil: no session file, no reply yet and so on.
public struct SessionStats: Sendable, Equatable {
    public var pid: Int
    /// no-session (not a Claude Code process, or it hasn't written its session file yet), no-transcript, read
    public var error: String?
    public var sessionId: String?
    /// Status Claude Code writes to its session file (idle, busy…), for reference only
    public var claudeStatus: String?
    /// Model ID, such as claude-opus-5-5
    public var model: String?
    public var modelName: String?
    /// The model's context limit (max_input_tokens in the model catalog)
    public var maxTokens: Int?
    /// Auto-compact window set by the user in ~/.claude/settings.json; nil if not set (Claude Code calls that auto)
    public var autoCompactWindow: Int?
    public var effort: String?
    /// Input-side tokens of the latest reply: input + cache_creation + cache_read, which is the context sent to the model in this turn
    public var inputTokens: Int?
    public var outputTokens: Int?
    /// Time of the latest reply
    public var at: Date?
    /// Whether the last block of the latest reply is tool or text; an empty string when a new message was just sent and has no reply yet
    public var last: String?
    public var tool: String?
    public var target: String?
    public var text: String?
    public var permissionMode: String?
    public var branch: String?
    /// When this Mac received these stats
    public var fetchedAt: Date

    public init(json v: JSONValue, fetchedAt: Date = Date()) {
        pid = v["p"].int ?? 0
        error = v["err"].string
        sessionId = v["sid"].string
        claudeStatus = v["st"].string
        model = v["m"].string
        modelName = v["mn"].string
        maxTokens = v["max"].int
        autoCompactWindow = v["acw"].int
        effort = v["e"].string
        inputTokens = v["in"].int
        outputTokens = v["out"].int
        at = v["at"].string.flatMap(Self.parseDate)
        last = v["last"].string
        tool = v["tool"].string
        target = v["tg"].string
        text = v["tx"].string
        permissionMode = v["pm"].string
        branch = v["br"].string
        self.fetchedAt = fetchedAt
    }

    /// The denominator Claude Code uses for its own percentage: the auto-compact window.
    /// Measured (DESIGN.md §17): Opus 5.5 with a model limit of 1M; `/context` shows “66.5k/400k tokens (17%)” and
    /// “Auto-compact window: auto (400k tokens)”, and used_percentage in statusLine is 17 too.
    /// For auto it is min(model limit, 400K) [inferred: 400K was only seen on models with a 1M limit, not verified on 200K models]
    public var contextWindow: Int? {
        if let w = autoCompactWindow { return maxTokens.map { min($0, w) } ?? w }
        return maxTokens.map { min($0, Self.autoWindow) }
    }

    public static let autoWindow = 400_000

    /// How much of the context is used (0…1), with the same denominator as Claude Code's /context; nil if the denominator is unknown
    public var contextFraction: Double? {
        guard let i = inputTokens, let w = contextWindow, w > 0 else { return nil }
        return min(1, Double(i) / Double(w))
    }

    /// Model name on the card: from the catalog if it's there (“Opus 5.5”), otherwise derived from the ID (claude-opus-5-5 → Opus 5.5)
    public var displayModel: String? {
        if let n = modelName, !n.isEmpty { return n }
        return model.map(Self.nameFromId)
    }

    public static func nameFromId(_ id: String) -> String {
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        // Drop the date suffix (20251001)
        if let l = parts.last, l.count == 8, Int(l) != nil { parts.removeLast() }
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version)
    }

    /// 270000 → 270K, 1000000 → 1M, 1234567 → 1.2M
    public static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 {
            let m = Double(n) / 1_000_000
            return m == m.rounded() ? "\(Int(m))M" : String(format: "%.1fM", m)
        }
        if n >= 1000 { return "\(Int((Double(n) / 1000).rounded()))K" }
        return "\(n)"
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

/// Quota parsed from the “Current …” lines of `claude -p /usage`
public struct QuotaReading: Sendable, Equatable {
    public struct Window: Sendable, Equatable {
        /// The part before the colon: Current session, Current week (all models), Current week (Fable)
        public var title: String
        public var usedPercent: Double
        public var resetsAt: Date?
        /// Reset time in the original words (shown in the UI when it can't be parsed)
        public var resetsText: String?
        public var windowMinutes: Double

        /// Fraction of the window that has passed (worked out backwards from the reset time)
        public func elapsedFraction(now: Date = Date()) -> Double? {
            guard let r = resetsAt else { return nil }
            let left = r.timeIntervalSince(now) / 60
            return min(1, max(0, 1 - left / windowMinutes))
        }

        public var isSession: Bool { title.lowercased().contains("session") }
        public var isAllModelsWeek: Bool {
            let t = title.lowercased()
            return t.contains("week") && (t.contains("all models") || !t.contains("("))
        }
    }

    public var windows: [Window]
    public var fetchedAt: Date
    /// How long the command took on the host
    public var ms: Int?

    public init(windows: [Window], fetchedAt: Date, ms: Int? = nil) {
        self.windows = windows
        self.fetchedAt = fetchedAt
        self.ms = ms
    }

    public var session: Window? { windows.first(where: \.isSession) }
    public var week: Window? { windows.first(where: \.isAllModelsWeek) }

    /// Example: `Current session: 2% used · 24m of 5h · resets Dec 19 at 6pm (Asia/Tokyo)`
    public static func parse(lines: [String], now: Date = Date(), ms: Int? = nil) -> QuotaReading {
        var out: [Window] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let title = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let rest = String(line[line.index(after: colon)...])
            guard let pct = firstMatch(#"([0-9]+(?:\.[0-9]+)?)\s*%\s*used"#, in: rest).flatMap(Double.init) else { continue }
            let minutes: Double = title.lowercased().contains("session") ? 300 : 10_080
            var w = Window(title: title, usedPercent: pct, resetsAt: nil, resetsText: nil, windowMinutes: minutes)
            if let r = rest.range(of: "resets ", options: .caseInsensitive) {
                let text = String(rest[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                w.resetsText = text
                w.resetsAt = parseReset(text, now: now)
            }
            out.append(w)
        }
        return QuotaReading(windows: out, fetchedAt: now, ms: ms)
    }

    /// `Dec 19 at 6pm (Asia/Tokyo)`, `6:30pm (Asia/Tokyo)`, `Dec 20 at 6am`
    public static func parseReset(_ text: String, now: Date) -> Date? {
        var body = text
        var tz = TimeZone.current
        if let open = text.lastIndex(of: "("), let close = text.lastIndex(of: ")"), open < close {
            let name = String(text[text.index(after: open) ..< close])
            if let z = TimeZone(identifier: name) { tz = z }
            body = String(text[..<open]).trimmingCharacters(in: .whitespaces)
        }
        body = body.replacingOccurrences(of: ",", with: "")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        // defaultDate fills in every field the text doesn't have (minutes and seconds too), so when the year is missing use 0:00 on January 1
        // of this year, and when there is only a time use 0:00 today; `now` would turn “6pm” into 18:40 (the quota.session self-test caught this)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let dayStart = cal.startOfDay(for: now)
        let yearStart = cal.date(from: cal.dateComponents([.year], from: now)) ?? dayStart
        f.defaultDate = yearStart
        let withDate = ["MMM d 'at' ha", "MMM d 'at' h:mma", "MMM d 'at' HH:mm", "MMM d ha", "MMM d h:mma", "MMM d"]
        for fmt in withDate {
            f.dateFormat = fmt
            if var d = f.date(from: body) {
                // No year given: assume this year; if that is more than half a day ago, it is next year (“Jan 2” said at the end of December)
                if d < now.addingTimeInterval(-12 * 3600) {
                    d = cal.date(byAdding: .year, value: 1, to: d) ?? d
                }
                return d
            }
        }
        f.defaultDate = dayStart
        for fmt in ["ha", "h:mma", "HH:mm"] {
            f.dateFormat = fmt
            if var d = f.date(from: body) {
                if d < now { d = d.addingTimeInterval(86400) }
                return d
            }
        }
        return nil
    }

    static func firstMatch(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }
}

/// Client of the stats helper: one exec channel, one request per line, replies matched by number.
public final class HostStats: @unchecked Sendable {
    public enum StatsError: Error, CustomStringConvertible {
        case closed(String)
        case timeout(String)
        case remote(String)

        public var description: String {
            switch self {
            case .closed(let s): return L("Readings channel closed: %@", s)
            case .timeout(let s): return L("Readings timed out: %@", s)
            case .remote(let s): return L("Readings helper error: %@", s)
            }
        }
    }

    private let stream: ExecStream
    private let lock = NSLock()
    private var nextId = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var buf = Data()
    private var closedReason: String?
    /// Total bytes received (to verify that every transfer is small)
    public private(set) var bytesIn = 0
    public private(set) var bytesOut = 0

    private init(stream: ExecStream) {
        self.stream = stream
    }

    /// Starts the script on a connected transport (SSH: an exec channel; Tailscale direct: a connection to islet-hostd); returns only once ping works
    public static func start(on transport: ExecTransport, claudePath: String, hcPath: String) async throws -> HostStats {
        let s = try await transport.openCommand(HostStatsScript.command(claudePath: claudePath, hcPath: hcPath), timeoutSeconds: 15)
        let h = HostStats(stream: s)
        s.setHandlers(onData: { [weak h] d in h?.received(d) }, onClose: { [weak h, weak s] e in
            let why = e.map { "\($0)" } ?? (s?.stderrText.isEmpty == false ? s!.stderrText : L("channel ended"))
            h?.closed(why)
        })
        _ = try await h.request("ping", timeout: 15)
        return h
    }

    public var isClosed: Bool { lock.withLock { closedReason != nil } }

    public func close() {
        stream.close()
        closed(L("closed on this Mac"))
    }

    /// Stats per pid. With `all` false only the ones that differ from last time come back (after a reconnect the helper is new, so all of them do)
    public func stat(pids: [Int], all: Bool = false, timeout: Double = 20) async throws -> [SessionStats] {
        guard !pids.isEmpty else { return [] }
        let list = pids.map(String.init).joined(separator: ",")
        let r = try await request("stat \(all ? "all " : "")\(list)", timeout: timeout)
        let now = Date()
        return (r["items"].array ?? []).map { SessionStats(json: $0, fetchedAt: now) }
    }

    /// Runs `claude -p /usage` once. Throws if there are no “Current” lines, with the first line of the output (not signed in, for example)
    public func usage(timeout: Double = 60) async throws -> (QuotaReading, raw: [String]) {
        let r = try await request("usage", timeout: timeout)
        let u = r["usage"]
        if let e = u["err"].string { throw StatsError.remote(L("usage: %@", e)) }
        let lines = (u["lines"].array ?? []).compactMap(\.string)
        let q = QuotaReading.parse(lines: lines, now: Date(), ms: u["ms"].int)
        if q.windows.isEmpty {
            throw StatsError.remote(L("usage returned no limit lines (exit code %@): %@", u["code"].int ?? -1, u["first"].string ?? ""))
        }
        return (q, lines)
    }

    /// Self-check that uses no quota: runs `claude auth status` the same way as usage. Returns (signed in, which way it ran, milliseconds)
    public func authCheck(timeout: Double = 30) async throws -> (loggedIn: Bool, via: String, ms: Int) {
        let r = try await request("auth", timeout: timeout)
        let a = r["auth"]
        if let e = a["err"].string { throw StatsError.remote(L("auth: %@", e)) }
        return (a["loggedIn"].int == 1, a["via"].string ?? "?", a["ms"].int ?? -1)
    }

    // MARK: Step 3: new session

    /// Recently used directories (the cwd recorded in the transcripts under ~/.claude/projects, by last use)
    public func recentDirs(timeout: Double = 15) async throws -> [HostDir] {
        let r = try await request("dirs", timeout: timeout)
        return (r["res"].array ?? []).map(HostDir.init(json:))
    }

    /// Path completion. Returns the candidate directories at this level, how many weren't listed, and the typed path itself (if it is a directory)
    public func complete(_ prefix: String, timeout: Double = 10) async throws -> PathCompletion {
        let r = try await request("complete \(HexArg.encode(prefix))", timeout: timeout)
        return PathCompletion(json: r["res"])
    }

    /// Earlier conversations in this directory (the latest 20)
    public func conversations(cwd: String, timeout: Double = 15) async throws -> [HostConversation] {
        let r = try await request("convs \(HexArg.encode(cwd))", timeout: timeout)
        return (r["res"].array ?? []).map(HostConversation.init(json:))
    }

    /// Whether the host has a transcript of this conversation (can `claude --resume` pick it up)
    public func hasConversation(cwd: String, sessionId: String, timeout: Double = 10) async throws -> Bool {
        let r = try await request("hasconv \(HexArg.encode(cwd)) \(sessionId)", timeout: timeout)
        return r["res"].int == 1
    }

    /// Models from the catalog offered for quick selection
    public func models(timeout: Double = 10) async throws -> [HostModel] {
        let r = try await request("models", timeout: timeout)
        return (r["res"].array ?? []).map(HostModel.init(json:))
    }

    // MARK: Step 4: copy the last reply

    /// Full text of this session's last model reply that has text. Throws if there is none
    public func lastReply(pid: Int, timeout: Double = 15) async throws -> (text: String, at: String) {
        let r = try await request("lastreply \(pid)", timeout: timeout)
        let v = r["res"]
        if let e = v["err"].string {
            switch e {
            case "none": throw StatsError.remote(L("This session has no reply yet"))
            case "no-session", "no-transcript": throw StatsError.remote(L("This session's transcript isn't on the host"))
            default: throw StatsError.remote(L("Reading the transcript failed: %@", e))
            }
        }
        return (v["text"].string ?? "", v["at"].string ?? "")
    }

    func request(_ body: String, timeout: Double) async throws -> JSONValue {
        let (id, line): (Int, Data) = lock.withLock {
            let i = nextId
            nextId += 1
            return (i, Data("\(i) \(body)\n".utf8))
        }
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<JSONValue, Error>) in
            let dead: String? = lock.withLock {
                if let r = closedReason { return r }
                pending[id] = k
                bytesOut += line.count
                return nil
            }
            if let dead {
                k.resume(throwing: StatsError.closed(dead))
                return
            }
            stream.write(line)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let k = self.lock.withLock({ self.pending.removeValue(forKey: id) }) else { return }
                k.resume(throwing: StatsError.timeout(body.split(separator: " ").first.map(String.init) ?? body))
            }
        }
    }

    private func received(_ d: Data) {
        var lines: [Data] = []
        lock.withLock {
            bytesIn += d.count
            buf.append(d)
            while let nl = buf.firstIndex(of: 0x0A) {
                lines.append(Data(buf[buf.startIndex ..< nl]))
                buf = Data(buf[(nl + 1)...])
            }
        }
        for l in lines where !l.isEmpty {
            guard let v = try? JSONValue.parse(l), let id = v["id"].int else { continue }
            guard let k = lock.withLock({ pending.removeValue(forKey: id) }) else { continue }
            if let e = v["err"].string, v["items"].array == nil, v["usage"].isNull, v["auth"].isNull, v["res"].isNull {
                k.resume(throwing: StatsError.remote(e))
            } else {
                k.resume(returning: v)
            }
        }
    }

    private func closed(_ why: String) {
        let waiting: [CheckedContinuation<JSONValue, Error>] = lock.withLock {
            if closedReason == nil { closedReason = why }
            let w = Array(pending.values)
            pending.removeAll()
            return w
        }
        for k in waiting { k.resume(throwing: StatsError.closed(why)) }
    }
}

// MARK: - Step 3: directories and conversations on the host

/// A directory on the host: path, last time Claude was used there, number of conversations, git branch, whether Claude trusts it
public struct HostDir: Sendable, Equatable {
    public var path: String
    public var lastUsed: Date?
    public var conversations: Int
    public var isGit: Bool
    public var branch: String?
    /// ~/.claude.json has hasTrustDialogAccepted for it or a parent directory
    public var trusted: Bool

    public init(json v: JSONValue) {
        path = v["p"].string ?? ""
        lastUsed = v["t"].int.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        conversations = v["n"].int ?? 0
        isGit = v["git"].int == 1
        branch = v["br"].string.flatMap { $0.isEmpty ? nil : $0 }
        trusted = v["tr"].int == 1
    }

    public init(path: String, lastUsed: Date? = nil, conversations: Int = 0, isGit: Bool = false, branch: String? = nil, trusted: Bool = false) {
        self.path = path
        self.lastUsed = lastUsed
        self.conversations = conversations
        self.isGit = isGit
        self.branch = branch
        self.trusted = trusted
    }
}

public struct PathCompletion: Sendable, Equatable {
    public var items: [String]
    public var more: Int
    /// About the typed path itself, if it is a directory
    public var dir: HostDir?
    public var home: String

    public init(json v: JSONValue) {
        items = (v["items"].array ?? []).compactMap(\.string)
        more = v["more"].int ?? 0
        dir = v["dir"].isNull ? nil : HostDir(json: v["dir"])
        home = v["home"].string ?? ""
    }
}

/// An earlier conversation: ID, last modified, title (set by the user, set by Claude, or the last or first message)
public struct HostConversation: Sendable, Equatable, Identifiable {
    public var sessionId: String
    public var modified: Date
    public var size: Int
    public var title: String
    public var lastPrompt: String?
    public var id: String { sessionId }

    public init(json v: JSONValue) {
        sessionId = v["sid"].string ?? ""
        modified = Date(timeIntervalSince1970: TimeInterval(v["t"].int ?? 0))
        size = v["sz"].int ?? 0
        title = v["ct"].string ?? v["ai"].string ?? v["fp"].string ?? v["lp"].string ?? L("(untitled)")
        lastPrompt = v["lp"].string
    }
}

public struct HostModel: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var shortName: String
    public var efforts: [String]

    public init(json v: JSONValue) {
        id = v["id"].string ?? ""
        name = v["n"].string ?? id
        shortName = v["s"].string ?? ""
        efforts = (v["ef"].array ?? []).compactMap(\.string)
    }
}
