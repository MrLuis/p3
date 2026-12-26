{$ifopt R+} r_on {$else} r_off {$endif}
{$ifopt Q+} q_on {$else} q_off {$endif}
{$ifopt C+} c_on {$else} c_off {$endif}
{$ifopt T+} t_on {$else} t_off {$endif}
{$ifopt D+} d_on {$else} d_off {$endif}
{$ifopt L-} l_off {$else} l_on {$endif}
{$ifopt O+} o_on {$else} o_off {$endif}
{$push}{$R-,Q-,C+,T+,H+,A-}
{$ifopt r-} r2_off {$endif} {$ifopt Q-} q2_off {$endif} {$ifopt C+} c2_on {$endif}
{$ifopt T+} t2_on {$endif} {$ifopt H+} h2_on {$endif} {$ifopt A-} a2_off {$endif}
{$include part.inc}
{$pop}
{$ifopt R+} r3_on {$else} r3_off {$endif}
{$ifopt H+} h3_on {$else} h3_off {$endif} {$ifopt A+} a3_on {$endif}
{$longstrings on}{$ifopt H+} h4_on {$endif}
{$packrecords 1}{$ifopt A-} a4_off {$endif}
{$assertions on}{$ifopt C+} c4_on {$endif}
{ what p3 always does, and what it ignores }
{$ifopt I+} i_on {$endif} {$ifopt J+} j_on {$endif} {$ifopt V+} v_on {$endif}
{$ifopt X+} x_on {$endif} {$ifopt Z+} z_on {$endif}
{$B+}{$ifopt B-} b_off {$endif} {$ifopt S+} s_on {$else} s_off {$endif}
{ the way it is used }
{$ifopt R+}{$define RWasOn}{$R-}{$endif}
{$ifopt R-} r5_off {$endif}
{$ifdef RWasOn}{$R+}{$endif}
{$ifopt R+} r6_on {$else} r6_off {$endif}
{ skipped: not looked at }
{$ifdef nowhere}{$ifopt what}{$endif}{$endif}
