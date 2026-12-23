# Inputs contain numbers and SHA-256 identifiers only. No links or credentials.
def lines: split("\n") | map(select(length>0));
($keys | lines) as $ids |
($probes | lines | map(tonumber)) as $checked |
($answers | lines | map(split(" ") | {key:.[1],value:(.[0]|tonumber)}) | from_entries) as $ok |
(.rows // [] | map({key:.key,value:.history}) | from_entries) as $previous |
[ $ids | to_entries[] |
  (.key+1) as $id | .value as $key |
  ($previous[$key] // []) as $past |
  ($checked | index($id) != null) as $fresh |
  ($past + (if $fresh then [{ts:$now,ms:$ok[$id|tostring]}] else [] end) | .[-10:]) as $samples |
  ($samples | map(.ms | numbers)) as $times |
  ($samples | length) as $n |
  ($times | length) as $k |
  (if $k>0 then ($times|add)/$k else null end) as $avg |
  (if $k>0 then ($times|map((.-$avg) as $v | $v*$v)|add / $k | sqrt) else null end) as $jitter |
  {id:$id,key:$key,history:$samples,fresh:$fresh,ms:$samples[-1].ms,
   availability:(if $n>0 then (100*$k/$n | round) else null end),
   mean:(if $k>0 then ($avg|round) else null end),
   jitter:(if $k>0 then ($jitter|round) else null end),
   score:(if $k>0 then ($avg+$jitter+1000*($n-$k)/$n | round) else null end)}
] as $rows |
($rows[] | select(.id==$active)) as $current |
(if $emergency then
    (if .active==$current.key then (.failures // 0) else 0 end) as $prior |
    if $current.fresh then (if $current.ms==null then $prior+1 else 0 end) else $prior end
 else 0 end) as $fails |
($emergency and $fails>=3) as $down |
($rows | map(select(.fresh and .ms!=null and (.id as $i | $eligible|index($i)!=null))) |
 sort_by(if $stable then .score else .ms end, .id) | first) as $best |
(.switched // 0) as $last |
{revision:$revision,rows:$rows,active:$current.key,failures:$fails,switched:$last,
 target: (if $best==null or $best.id==$active then null
    elif $down then $best.id
    elif $emergency and $fails>0 then null
    elif ($auto|not) or ($last<=$now and $now-$last<300 and $current.ms!=null) then null
    elif ($eligible|index($active))==null or $current.ms==null then $best.id
    elif (if $stable then $current.score-$best.score else $current.ms-$best.ms end) as $diff |
         $diff>0 and $diff >= $margin then $best.id
    else null end)}
