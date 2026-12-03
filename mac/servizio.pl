#!/usr/bin/perl
# SERVIZIO SPOTIFY PER IL MAC DELLA CASSA (Cairo On Ice, Leonard Lab, 03/12/2026)
# Ascolta SOLO su http://127.0.0.1:8730 (non è raggiungibile da altri computer) e comanda
# l'app Spotify del Mac con AppleScript, per l'app della pista:
#   GET /spotify/stato            -> {"ok":true,"suona":true,"sessioni":1,"volume":70}
#   GET /spotify/volume?v=25&ms=350  abbassa al 25% del volume di prima (lo ricorda)
#   GET /spotify/volume?v=100&ms=900 rimette il volume com'era prima dell'annuncio
#   GET /spotify/pausa  /spotify/play  /spotify/avanti   GET /ping
# Se il volume non si può cambiare risponde {"ok":false,...}: allora l'app mette Spotify in PAUSA.
# Solo moduli già presenti nel perl del Mac. Registro: ~/Library/Logs/pista_spotify.log
use strict;
use warnings;
use IO::Socket::INET;
use Time::HiRes qw(sleep);

my $PORTA = $ENV{PISTA_PORTA} || 8730;
my $OSA = $ENV{PISTA_OSASCRIPT} || '/usr/bin/osascript';
my $REG = $ENV{PISTA_LOG} || "$ENV{HOME}/Library/Logs/pista_spotify.log";
my $salvato;   # volume di Spotify prima dell'annuncio (undef = non abbassato)

sub scrivi_log {
  my ($m) = @_;
  if (open(my $f, '>>', $REG)) { my @t = localtime; printf $f "%04d-%02d-%02d %02d:%02d:%02d %s\n", $t[5]+1900, $t[4]+1, @t[3,2,1,0], $m; close $f; }
}

# esegue un AppleScript e ritorna (uscita, errore)
sub as {
  my ($codice) = @_;
  my $pid = open(my $p, '-|');
  if (!defined $pid) { return ('', 'impossibile avviare osascript'); }
  if ($pid == 0) { open(STDERR, '>&', \*STDOUT); exec($OSA, '-e', $codice) or exit 127; }
  local $/; my $out = <$p>; close $p; my $rc = $? >> 8;
  $out = '' unless defined $out; $out =~ s/\s+$//;
  return $rc == 0 ? ($out, '') : ('', $out || "osascript uscito con $rc");
}

my $SE_APERTO = 'if application "Spotify" is running then';
sub leggi {   # -> (aperto, suona, volume, errore)
  my ($o, $e) = as("$SE_APERTO\ntell application \"Spotify\" to return (player state as string) & \"|\" & (sound volume as string)\nelse\nreturn \"chiuso\"\nend if");
  return (0, 0, undef, spiega($e)) if $e;
  return (0, 0, undef, '') if $o eq 'chiuso';
  my ($st, $vol) = split /\|/, $o;
  return (1, ($st || '') eq 'playing' ? 1 : 0, (defined $vol && $vol =~ /^\d+$/) ? $vol + 0 : undef, '');
}
sub spiega {
  my ($e) = @_;
  return "manca il permesso: Impostazioni di Sistema > Privacy e sicurezza > Automazione > consenti Spotify" if $e =~ /-1743|not allowed|non .* autorizzat/i;
  return $e;
}
sub imposta_volume { my ($v) = @_; my (undef, $e) = as("$SE_APERTO\ntell application \"Spotify\" to set sound volume to $v\nend if"); return $e; }

sub sfuma {   # dal volume attuale a $dest in $ms millisecondi; ritorna errore o ''
  my ($da, $dest, $ms) = @_;
  my $passi = $ms > 0 ? int($ms / 120) : 0; $passi = 1 if $passi < 1; $passi = 8 if $passi > 8;
  for my $i (1 .. $passi) {
    my $v = int($da + ($dest - $da) * $i / $passi + 0.5);
    my $e = imposta_volume($v); return spiega($e) if $e;
    sleep(($ms / 1000) / $passi) if $i < $passi && $ms > 0;
  }
  return '';
}

sub json {
  my (%h) = @_;
  return '{' . join(',', map {
    my $v = $h{$_};
    my $s = !defined $v ? 'null' : $v =~ /^(true|false)$/ ? $v : $v =~ /^-?\d+$/ ? $v
      : do { (my $x = $v) =~ s/(["\\])/\\$1/g; $x =~ s/[\r\n]+/ /g; "\"$x\"" };
    "\"$_\":$s";
  } sort keys %h) . '}';
}
sub vero { $_[0] ? 'true' : 'false' }

sub risposta {   # percorso -> json
  my ($via, %q) = @_;
  if ($via eq '/ping') { return json(ok => 'true', servizio => 'pista-spotify-mac'); }
  my ($aperto, $suona, $vol, $err) = leggi();
  if ($via eq '/spotify/stato') {
    return json(ok => vero(!$err), suona => vero($suona), sessioni => $aperto ? 1 : 0, volume => $vol, errore => $err || undef);
  }
  return json(ok => 'false', errore => $err) if $err;
  return json(ok => 'false', errore => 'Spotify non è aperto sul Mac') unless $aperto;
  if ($via eq '/spotify/volume') {
    my $v = defined $q{v} && $q{v} =~ /^\d+$/ ? $q{v} : 100; $v = 100 if $v > 100;
    my $ms = defined $q{ms} && $q{ms} =~ /^\d+$/ ? $q{ms} : 400; $ms = 3000 if $ms > 3000;
    return json(ok => 'false', errore => 'volume di Spotify non leggibile') unless defined $vol;
    my $dest;
    if ($v >= 100) { $dest = defined $salvato ? $salvato : $vol; undef $salvato; }
    else { $salvato = $vol unless defined $salvato; $dest = int($salvato * $v / 100 + 0.5); $dest = 1 if $dest < 1 && $salvato > 0; }
    my $e = sfuma($vol, $dest, $ms);
    return json(ok => 'false', errore => "volume non cambiato: $e") if $e;
    my (undef, undef, $dopo) = leggi();
    # controllo: se Spotify non ha davvero cambiato il volume, l'app usa la pausa
    return json(ok => 'false', errore => 'Spotify non ha cambiato il volume') if defined $dopo && abs($dopo - $dest) > 3;
    return json(ok => 'true', volume => $dest, suona => vero($suona));
  }
  if ($via eq '/spotify/pausa') { my (undef, $e) = as("tell application \"Spotify\" to pause"); return json(ok => vero(!$e), eraAccesa => vero($suona), errore => $e ? spiega($e) : undef); }
  if ($via eq '/spotify/play') {
    my (undef, $e) = as("tell application \"Spotify\" to play");
    # se era rimasto abbassato (app chiusa a metà annuncio) lo rimette com'era
    if (!$e && defined $salvato && defined $vol && $vol < $salvato) { sfuma($vol, $salvato, 600); undef $salvato; }
    return json(ok => vero(!$e), errore => $e ? spiega($e) : undef);
  }
  if ($via eq '/spotify/avanti') { my (undef, $e) = as("tell application \"Spotify\" to next track"); return json(ok => vero(!$e), errore => $e ? spiega($e) : undef); }
  return json(ok => 'false', errore => "comando sconosciuto: $via");
}

my $srv = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => $PORTA, Listen => 10, ReuseAddr => 1, Proto => 'tcp')
  or do { scrivi_log("porta $PORTA occupata o non apribile: $!"); die "porta $PORTA: $!\n"; };
scrivi_log("servizio avviato su 127.0.0.1:$PORTA");
$SIG{PIPE} = 'IGNORE';

while (my $c = $srv->accept) {
  eval {
    local $SIG{ALRM} = sub { die "tempo scaduto\n" };
    alarm 15;
    my $riga = <$c>; $riga = '' unless defined $riga;
    my %intest;
    while (my $h = <$c>) { last if $h =~ /^\r?\n$/; $intest{lc $1} = $2 if $h =~ /^([^:]+):\s*(.*?)\r?$/; }
    my ($metodo, $url) = $riga =~ /^(\w+)\s+(\S+)/;
    $metodo ||= ''; $url ||= '/';
    my $orig = $intest{origin} || '*';
    my $cors = "Access-Control-Allow-Origin: $orig\r\nVary: Origin\r\nAccess-Control-Allow-Methods: GET, OPTIONS\r\n"
      . "Access-Control-Allow-Headers: *\r\nAccess-Control-Allow-Private-Network: true\r\nCache-Control: no-store\r\n";
    if ($metodo eq 'OPTIONS') {
      print $c "HTTP/1.1 204 No Content\r\n${cors}Content-Length: 0\r\nConnection: close\r\n\r\n";
    } else {
      my ($via, $qs) = split /\?/, $url, 2;
      my %q = map { my ($k, $v) = split /=/, $_, 2; ($k => defined $v ? $v : '') } grep { length } split /&/, ($qs || '');
      my $corpo = risposta($via, %q);
      scrivi_log("$via -> $corpo") unless $via eq '/spotify/stato' || $via eq '/ping';
      print $c "HTTP/1.1 200 OK\r\n${cors}Content-Type: application/json; charset=utf-8\r\nContent-Length: " . length($corpo) . "\r\nConnection: close\r\n\r\n$corpo";
    }
    alarm 0;
  };
  scrivi_log("errore: $@") if $@;
  close $c;
}
