BEGIN;
CREATE OR REPLACE FUNCTION public.final_round_new_group(rid uuid,pid uuid,iid uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
 SELECT EXISTS (
 SELECT 1 FROM draft_idols i WHERE i.id=iid AND public.random_round_eligible(i.id,9)
 AND NOT EXISTS (SELECT 1 FROM draft_players p CROSS JOIN LATERAL jsonb_array_elements(p.team) t WHERE p.room_id=rid AND t->>'id'=i.id::text)
 AND NOT EXISTS (SELECT 1 FROM draft_players p CROSS JOIN LATERAL jsonb_array_elements(p.team) t JOIN draft_idols own ON own.id::text=t->>'id' WHERE p.room_id=rid AND p.id=pid AND own.group_name=i.group_name)
 );
$$;
REVOKE ALL ON FUNCTION public.final_round_new_group(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.check_final_round_pick()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE r draft_rooms; pid uuid; iid uuid;
BEGIN
 SELECT * INTO r FROM draft_rooms WHERE id=NEW.room_id;
 IF NOT r.is_random_match OR r.league_mode='shuffle' OR r.logical_round<>9 OR r.status<>'playing' THEN RETURN NEW; END IF;
 IF TG_TABLE_NAME='draft_players' THEN
   IF NEW.pending_round IS DISTINCT FROM r.round_no THEN RETURN NEW; END IF;
   pid:=NEW.id; iid:=NEW.pending_idol;
 ELSE pid:=NEW.player_id; iid:=NEW.idol_id; END IF;
 IF iid IS NULL THEN RETURN NEW; END IF;
 IF NOT public.final_round_new_group(r.id,pid,iid) AND EXISTS (SELECT 1 FROM draft_idols i WHERE public.final_round_new_group(r.id,pid,i.id)) THEN
 RAISE EXCEPTION '第9巡は未獲得グループから指名してください'; END IF;
 RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.check_final_round_pick() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS final_round_pending ON public.draft_players;
CREATE TRIGGER final_round_pending BEFORE UPDATE OF pending_idol,pending_round ON public.draft_players FOR EACH ROW EXECUTE FUNCTION public.check_final_round_pick();
DROP TRIGGER IF EXISTS final_round_pick ON public.draft_picks;
CREATE TRIGGER final_round_pick BEFORE INSERT ON public.draft_picks FOR EACH ROW EXECUTE FUNCTION public.check_final_round_pick();
CREATE OR REPLACE FUNCTION public.get_draft_room_mode(p_code text,p_token uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE result jsonb; r public.draft_rooms; eligible jsonb; fallback boolean:=false; pid uuid;
BEGIN
  result:=public.get_draft_room(p_code,p_token);
  SELECT * INTO r FROM public.draft_rooms WHERE code=result->>'code';
  IF r.is_random_match THEN
    IF r.logical_round=9 AND r.league_mode IS DISTINCT FROM 'shuffle' THEN
      SELECT id INTO pid FROM public.draft_players WHERE room_id=r.id AND token=p_token;
      SELECT coalesce(jsonb_agg(i.id ORDER BY i.id),'[]'::jsonb) INTO eligible FROM public.draft_idols i WHERE public.final_round_new_group(r.id,pid,i.id);
      fallback:=jsonb_array_length(eligible)=0;
      IF NOT fallback THEN RETURN result || jsonb_build_object('draft_mode','random_rounds','league_mode',r.league_mode,'eligible_idol_ids',eligible,'color_rounds',r.color_rounds,'final_round_fallback',false); END IF;
    END IF;
    SELECT coalesce(jsonb_agg(i.id ORDER BY i.id),'[]'::jsonb) INTO eligible FROM public.draft_idols i
    WHERE public.random_color_eligible(i.id,r.logical_round,r.color_rounds);
    RETURN result || jsonb_build_object('draft_mode','random_rounds','eligible_idol_ids',eligible,'color_rounds',r.color_rounds,'league_mode',r.league_mode,'final_round_fallback',fallback);
  END IF;
  IF r.league_mode IN ('league1','league2') THEN
    SELECT coalesce(jsonb_agg(i.id ORDER BY i.id),'[]'::jsonb) INTO eligible FROM public.draft_idols i
    WHERE i.active AND i.group_name=ANY(r.league_groups) AND i.group_name NOT IN ('卒業メンバー','脱退者');
    RETURN result || jsonb_build_object('draft_mode',r.league_mode,'eligible_idol_ids',eligible);
  END IF;
  RETURN result || jsonb_build_object('draft_mode',CASE WHEN r.include_graduates THEN 'history' ELSE 'current' END);
END; $$;


COMMIT;
