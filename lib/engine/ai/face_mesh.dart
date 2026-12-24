import 'dart:math' as math;
import 'dart:typed_data';

import 'spatial.dart';
import 'vision.dart';

/// Lưới tam giác phủ khuôn mặt: 468 điểm mốc (bỏ tròng mắt) và một vành ngoài cho mép phấn tan dần.
/// Lòng miệng để trống. Tự dựng bằng phép chia Delaunay trên khuôn mặt trung bình đã mở miệng, mở mắt.
const meshPoints = 468 + 36;

/// Vành ngoài cách tâm mặt xa hơn đường viền chừng này lần.
const meshRing = 1.16;

/// Tọa độ các đỉnh lưới (x, y) theo điểm ảnh của khung w×h.
Float32List meshOf(FaceInfo f, double w, double h) {
  final out = Float32List(meshPoints * 2);
  for (var i = 0; i < 468; i++) {
    out[i * 2] = f.u(i) * w;
    out[i * 2 + 1] = f.v(i) * h;
  }
  var cx = 0.0, cy = 0.0;
  for (final i in faceOval) {
    cx += out[i * 2] / faceOval.length;
    cy += out[i * 2 + 1] / faceOval.length;
  }
  for (final (k, i) in faceOval.indexed) {
    out[(468 + k) * 2] = cx + (out[i * 2] - cx) * meshRing;
    out[(468 + k) * 2 + 1] = cy + (out[i * 2 + 1] - cy) * meshRing;
  }
  return out;
}

/// Các tam giác đang quay mặt về phía ống kính. Mặt nghiêng thì phần khuất bị lật ngược: bỏ, để màu không chồng hai lớp.
Uint16List meshFacing(Float32List p) {
  final t = meshTriangles, out = Uint16List(t.length);
  var n = 0;
  for (var i = 0; i < t.length; i += 3) {
    final a = t[i] * 2, b = t[i + 1] * 2, c = t[i + 2] * 2;
    if ((p[b] - p[a]) * (p[c + 1] - p[a + 1]) - (p[b + 1] - p[a + 1]) * (p[c] - p[a]) <= 0) continue;
    out[n++] = t[i];
    out[n++] = t[i + 1];
    out[n++] = t[i + 2];
  }
  return Uint16List.sublistView(out, 0, n);
}

/// Khoảng cách hai bên mặt trên lưới (điểm ảnh).
double meshSize(Float32List p) => math.sqrt(math.pow(p[454 * 2] - p[234 * 2], 2) + math.pow(p[454 * 2 + 1] - p[234 * 2 + 1], 2));

final Uint16List meshTriangles = () {
  final c = _packed.codeUnits, out = Uint16List(c.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = (c[i * 2] - 35) * 90 + c[i * 2 + 1] - 35;
  }
  return out;
}();

const _packed =
    r"(/$m'-$m(/'D#k#.#I#.#k###B#<%S#<#B%Q&'#$#'#$&'&w$<#S#T#S$<%J#O$F%`$F#O#$%z$m'D$m%z##&w&'(.#$&w#6#&%2#(%2#&%3#$#O#'#d$4%M$4#d#e&(#'&.#'&(&'#'#P#V#P#'#O#(%g&.%g#(%2#'#(&."
    r"#(#'#V#&#(#V'\&2'X&2'\#+%4$C#)$C%4%3#:$b#9$b#:$Z#\%G%)%G#\%C$@$A$-$A$@%U#H###k###H$m%0#)$C#)%0$q$b$g$f$g$b$Z&e#,$`#,&e&2#+#,&2#,#+#Z#d#>%N#>#d%M'7'<'1'<'7';'t&<&3&<'t&e"
    r"(5$6(X$6(5#-#I#.#u#.##&C##%z&C#.&C%{#.#/#u#/#.&M#.%{&M$V$p%a$p$V$m#/#0#u#0#/&M$-$.$@$.$-$W&^&_'.&_&^&q#w#3#4#3#w#x#1#2#y#2#1&R#3&O#4&O#3&P$#$)$($)$#$$#2#3#x#3#2&P%h&h'A"
    r"&h%h%n$7#*$l#*$7#<#4&O&N%6'G$x'G%6'g#4#5#v#5#4&N&U&Y&Z&Y&U&T'-$'#6$''-#%$F#$#6$7%T%S%T$7#;%a#7%`#7%a$*$m$V#%$1#b#g#b$1$2#*$j$l$j#*%e#8(S(T(S#8$k$h$Z$Y$Z$h$g%3#&$w$B#R$A"
    r"#R$B$;$Y#;$l#;$Y#:#:#9%V%K$L$O$L%K$<$l#;$7#;#:%U%T%U$@%U%T#;#*#<#D#w%%%$%%#w#v$:%Q$E%Q$:$K#9#=%V#=#9$c%0#Z#+#Z%0%,%W$9%X$9%W#=#>%M#?#>$i#@$i#>$h%N%O#W%O%N#@$c#9$b#>#?$h"
    r"$9$d$N$d$9#=#>#@%N$j#@$i#@$j#A#W%O#X#@#A%O#<%Q$K#X%P#Q%P#X%O#Q$e#i$e#Q$E#w#4#v$>$=$8$=$>$D$?#U$>#U$?$.#C%8$U%8#C%1%7%?%8%?%7%6#*#D%e#D#<$K%e%f#A%f%e#D$k#j$T#j$k#8#](N%F"
    r"(N#]$S%R%Y$=%Y%R(Q#B#F%Q#F#B$8#F$e$E$e#F$X%f#D$K%G%C%E%S$>#B$>%S$?%_#^#n#^%_%Z#H#J$p#J#H#l%_$p$n$p%_#n#l#H#k#u#t#I$o%Z%J%Z$o#^#l#k#L#q%.#p%.#q%&#J#K$n#K#J#m#q#N#a#N#q#p"
    r"%:$J#c$J%:#G#J#M#m#M#J#l#t#k#I#k#t#L#s#l#L#l#s#M%'#q%(#q%'%&#K%($%%(#K%'$Q%A$r%A$Q$P#]%/$S%/#]%F%]%`#7%`%]#O#P#O%\#V%[#&%[#V$O#b#i#j#i#b#Q%P%O#A$:$E#Q$G$W$-$W$G%@%V#=%W"
    r"$;%H#R%H$;$w$/#c$J#c$/#S#c%Z$+%Z#c%J#r%^#_%^#r%\$G$-#R#T#S$/$W$J#G$J$W#T$=$X$8$X$=%Y%<$.#G$.%<#U%9%C#\%C%9%A$L#T%@#T$L$<#V#P$O#h$2$1$2#h#e#d%N#e#X$2#W$2#X#b#X#Q#b$2#e#W"
    r"#8#Y#g#Y#8(T#Y(T(U%M$4#[#,#Z$4#?#[$g#[#?%M%L$4#Z$4%L#[#=$c$d%D%/%F%/%D%>%)%(#`%(%)$%%9#`#N#`%9#\%D$\%*$\%D$M#N%A%9%A#N%B$p$,$*$,$p#n#S%J#c#O%^%\%^#O%]$n$p#J#r#_#n$,%]$*"
    r"%]$,#_#`#\%)%(#o#`#o%(#a#N#`#o#a#N#o#a%(#q#K%&%'%&#K#m#8#g#j#b#j#g%G$%%)$%%G%=$n#K$%#e%N#W#e$5$4$5#e#h$`$4$5$4$`#,$5$6#-$6$5#h#f$1$0$1#f#h$0(V(W(V$0(U#Y$1#g$1#Y$0#h#f$6"
    r"#E$e$X$e#E$H#j#i$T#i$e$T#m#M%.#n#^$o#n#_$,#N#p$[#t#s#L#{$|#|$|#{${%.#M#s%\%K#P%K%\#r#r#n$o%.$)#p%8%1#v#v#5%8#2#x#y#|$|%##x#w%$$|#y%##y$|${#1#y#z#y#x%##z#y${$(#|$##|$(#{"
    r"#|%#$#$#%#$$$)$[#p$[$)$$%##x%$$[$$$3%$$3$$$3%$%%$n%:$+%:$n%=%R$=$D$R$\$z$\$R$D$R(P$&(P$R(O$'#%$V$'$V#6#7$*%]$p$m#H%Z%_$+$+%:#c#R$-$A$.$W#G#:%V%U$@$?%T$?$@$.$J#T$/#f$0(W"
    r"$0#Y(U$s%1$^%1$s%;$[%;%B%;$[$3$5#-$`$6#f(X(X#f(W%S#<$7#F$8$X$8#B$>%,%c%b%c%,%0$N%b$9%b$N$v$:#Q%P%f%P#A%P%f$:$E%Q#F$I$B%W$B$I$;#R%H$G%I%K#r%K%I$<%R$D$&$>#U$D%S%T$?$A%U%V"
    r"$B$A%V%V%W$B%+$;$I$;%+$w%c%0%d$&$D$R$D#U$\$e$H$T#6$V$F$F%a%`%a$F$V%[$O%5%@#T$W$k$T$H$H#E(Q%Y(Q#E%W%X$I%X%d$I%d%X%c$K$:%f%5%@$G%@%5$L$O#P%K$M(O$z(O$M%F(N$S(M(O%F(N%b$v%-"
    r"%L%,%-%,%L#Z$L%5$O%E$P$u$P%E%A%B$s$_$s%B%;$S$u(M$u$S%E$P$Q$u$3%1%;%1$3%%$^(K$_(K$^(J(O$R$z$U$y(J$y$U%?#C$U$^$U(J$^%a$p$*#E$X%Y#:$Y$Z$i$l$j$l$i$Y$Y$i$h$h#?$g#N$[%B$\#U%*"
    r"$\$M$z$](H(I(H$]$a$t$y%?$y$t$]$]$x$a$x$]$t%B$_$r#C$^%1$Q$_(L$_$Q$r$^$_$s(J$y(I$`#-&f%u','g',%u'5$a(G(H(G$a(F$g#[$f$v$d$c$d$v$N$c$b$f$v$c$f$f#[%L#A$j%e$k$H(R$k(R(S$m#%'-"
    r"$n$+%_$n$%%=#r$o%I%I%J$<%J%I$o%l'7'1'7%l%k#)$q'\#+$q%0$q#+'\%?$U%8%7%8#5$u$Q(M(M$Q(L%-$f%L$f%-$v$w#&%[%3%+$C%+%3$w$x$t%6'`#5&N#5'`%7$a$x'4(I$y$]$$%#%$#v%1%%%&#m%.#U%<%*"
    r"%*%>%D%>%*%<$C%+%d%+$I%d%b%-%,%G%E%>$S%/%E%0$C%d%4&t'^&t%4#)%2'^%g'^%2%4%2%3%4$w%[%H%5$G%H%6$t%?%6%7'g&O'P'Q'P&O&P%C%A%E#G%:%=#G%=%<%<%=%>%>%=%G%/%>%E$r%A%B$M%D%F%5%H%["
    r"%R$&(P%X$9%b%R(P(Q%]#_%^%X%b%c&+&m&,&m&+'r&n&o&i&o&n&u&q&r(#&r&q&^&f&=&e&=&f&@&h'|%m'|&h'{(/(.%i(.(/&w'D(/&[%j(:(;(:%j&1%h'?(3'?%h'A&b&:&c&:&b&?'p'_()'_'p&x'1'='0'='1'<"
    r"&r&s($&s&r&*%k%l($'?'A'>'s'#&m'#'s'&%l%m(#%m%l'0%m'A&h'A%m'0(#'|&q'|(#%m%u'g'`%n%h%v'y&k&v&k'y&|#)'\&t%k%o'8%o%k($&j(%(&(%&j%o%p'>'='>%p%r%p&<'v&<%p'u%r&/'w&/%r'v&j'9%o"
    r"'9&j'%%p%q'u%q%p'=%k'8'7'?%r%s%r'?'>%r%p'v'w&/&0%t&|'y&|%t%n%s%r'w'w'x%s'x'w&0'g%7'`%n%t'{':%w'/%w':&y$x'G'4&p&-&_&-&p&o'H'*(A'*'H'm%v(4&|(4%v(3%n%v&|%v%h(3&4'o'k'o&4'U"
    r"&B'@'+'@&B%j'z('(>(''z&n%x':'/':%x&v%t%x&i%x%t'y(4(3%s&o'{%t'{&o&p'k'o'm(-&6((&6(-&F(-'B'D'B(-&\%z%|&D%|%z'D%z&D&C&L&M%{&C&D&$(('C'r'C((&6&Z'Z&H'Z&Z&Y&&&I&G&I&&'2%|&#&E"
    r"&#%|'B&#&W'T&W&#'B&%%|&E%|&%&D&C&L%{&L&C&$&D&K&$&K&D&%'('i'''i'('E&#'T'S&5'['n'[&5'*(.(+%i(+(.&'()&.%g&.()'&&'&((*'#&,&m&,'#'h&v&k&)'x&0&)&A&:&B&:&A&)'p&l&*&l'p'J%o($(%"
    r"&x'.'h'.&x&^&;(('r((&;&\&;&`&{&`&;&+(,&J&7&J(,(*&+&,&`&^&x&*&{'.%y'.&{&,'a'k'i'k'a&4&_'d%y'd&_&-'/&i%x&i'/&n&(&.'&&c&0&/&0&c&:'v&<&=&/&=&c&=&/'v&)&0&:&1%j&?&c&=&@&1(9(:"
    r"(9&1(8&3&<'u&e't&2%q&3'u&3%q'<'8'I';'I'8'9&W'o'U'o&W'e'['l'n'l'['f&8'a&&'a&8&4'i&&'a&&'i'c&u'3&-'3&u')'n(@&5(@'n(?&m'r'C'D&]&F&]'D&[&7(+(,(+&7&]&7&J&F%|'D'B(+&]%i&8&&&G"
    r"&G'T&8'T&G&9&4&8'U&#'R'Z'R&#'S'T&9&I&G&I&9&B&:&?&?%j&B&+&;'r'b&{%y&{'b&;&<&e&=&c&@&b&g&@&f&@&g&>&b&1&?&1&b&a&g&f#-&>(6(7(6&>&g&b&>&a&>&b&@&f&e$`&)&A':&y':'+&A&B'+':&A'+"
    r"&%&E'Z&E&#'Z'S&I'R&I'S'T&6&F'C'D&F(-&7&F&]&K&L&$&I'2&H&I&H'Z&%'Z&K's(*&((*'s&J'C&F'q&F&J'q&I'Z'R'`']%u']'`&N&N&O'Q&P#2&Q&U'N&T'N&U'O&Q#2&R'N&Q'M&Q'N'O&P&Q'O'N&S&T&S'N'M"
    r"&Q&R'M&Y&T&S'O&U&V&Z&V&U&V&Z&H&P'O'P&V&H'2&d'P&V'P&d'Q&V'2&d'U&8'T'U'T&W'b'B&\'B'b&W'3')'L&n'z&u('(=(>(=('%w%i&]&[%i&[(/'b&\&;(-((&\'.&_%y&^&*&r($%l(#&p&q'|&q&p&_&`&,&{"
    r"&1&a(8&a&>(7(8&a(7'c'Q&d'Q'c']&&&d'2&d&&'c&g#-(5(6&g(5&h%n'{&o&u&-%t&i&o(0&j(&&j(0'%(2&z'W&z(2(&'y&v%x'x(4%s(4'x&k&)&k'x&s&z(%&z&s&l&*&l&s%g'^'J's'q&J'q's&m')'z&X'z')&u"
    r"('&n'/'|'{&p(#&r($(%($&s(1'\'X'\(1(2'W&l'J&l'W&z&)':&v#6&w'-&w(/'-&,'h'.'&()'_&*&x'p'@(<&y(<'@(;%w&y(='+'@&y(&(2(1(&(%&z&k&|(4&('&'s'h'_&x'_'h'#'$(?'n(?'$'L(?&X(>&X(?'L"
    r"'t'X&2'X't'Y'%'Y'I'Y'%(0'_'#'&'['m'f'm'['*(B'6'('6(B(C'5']'F']'5%u'('''H(A'('H'((A(B&X'L')'m'H'''*&5(@','5(D'/%w(''0'>'A'>'0'='0%l'1%q'='<'3'l'V'l'3'$&-'3'V'$'3'L$a'4(F"
    r"'K'G'g'G'K'4(F'4(E','K'g'K',(D'5'6(C'6'5'F'6'j'E'j'6'F'('6'E&3'<';'I'9'%'7'8';'8%o'9&3';'t'?%s(3'@%j(;&m'C'q'c'i'E']'c'j'*(@(A';'I'Y';'Y't'^&t'W%g'J()'4'K(E'K(D(E'O&V'P"
    r"']&N'Q'd&-'V'V'f'd'f'V'l'W&t(2'W'J'^'Y(0'X'm'o'f&t'\(2'F']'j()'J'p'i'k'm'b%y'e&W'b'e'c'E'j'e%y'd'e'd'f'e'f'o'''i'm'l'$'n&X'z(>(1'X(0&y(<(=&'(*(+(+(*(,(0(&(1'5(C(D$_(K(L"
    r"$H(Q(R";
