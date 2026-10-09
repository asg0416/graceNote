import { serve } from "https://deno.land/std@0.168.0/http/server.ts"
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.89.0"
import { needsPersonReview, toOnboardingMemberships } from './person-match.ts';

const corsHeaders = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

interface RequestBody {
    phone: string;
    code: string;
    fullName?: string;
    purpose?: 'admin_upgrade';
}

serve(async (req) => {
    if (req.method === 'OPTIONS') {
        return new Response('ok', { headers: corsHeaders })
    }

    try {
        const supabase = createClient(
            Deno.env.get('SUPABASE_URL') ?? '',
            Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
        )

        if (req.method !== 'POST') {
            return new Response(JSON.stringify({ error: 'method_not_allowed' }), { status: 405, headers: corsHeaders });
        }
        const token = req.headers.get('Authorization')?.match(/^Bearer (.+)$/i)?.[1];
        const { data: authData, error: authError } = token
            ? await supabase.auth.getUser(token)
            : { data: { user: null }, error: null };
        if (authError || !authData.user) {
            return new Response(JSON.stringify({ error: 'authentication_required' }), { status: 401, headers: corsHeaders });
        }
        const body: RequestBody = await req.json();
        const { phone, code, fullName } = body;
        const cleanPhone = typeof phone === 'string' ? phone.replace(/[^0-9]/g, '') : '';
        if (!/^01[0-9]{8,9}$/.test(cleanPhone) || typeof code !== 'string' || !/^[0-9]{6}$/.test(code)
            || (fullName !== undefined && (typeof fullName !== 'string' || fullName.length > 100))) {
            throw new Error('올바른 전화번호와 인증번호를 입력해 주세요.');
        }
        // Consume the code once and retain a short-lived, server-only ownership proof.
        const { data: verified, error: verificationError } = await supabase.rpc('consume_phone_verification', {
            p_user_id: authData.user.id, p_phone: cleanPhone, p_code: code,
        });
        if (verificationError) throw new Error('인증 처리에 실패했습니다. 잠시 후 다시 시도해 주세요.');
        if (!verified) throw new Error('인증번호가 잘못되었거나 만료되었습니다. 다시 요청해 주세요.');

        // Only a successfully verified phone owner may receive account hints.
        if (body.purpose !== 'admin_upgrade') {
            const { data: duplicateRows, error: duplicateError } = await supabase.rpc('check_phone_exists', {
                p_phone: cleanPhone, p_user_id: authData.user.id,
            });
            if (duplicateError) throw new Error('계정 확인에 실패했습니다. 잠시 후 다시 시도해 주세요.');
            const duplicate = duplicateRows?.[0];
            if (duplicate?.p_exists) {
                return new Response(JSON.stringify({
                    error: 'account_exists', message: '이미 가입된 계정이 있습니다. 기존 계정으로 로그인해 주세요.',
                    masked_email: duplicate.p_masked_email, full_name: duplicate.p_full_name,
                }), { status: 409, headers: { ...corsHeaders, 'Content-Type': 'application/json' } });
            }
        }

        // Verify uniqueness against people before selecting current affiliations.
        // Historical identities must not be silently merged by a shared phone.
        let personQuery = supabase.from('people')
            .select('id').eq('normalized_phone', cleanPhone);
        if (fullName && fullName.trim().length > 0) {
            personQuery = personQuery.eq('display_name', fullName.trim());
        }
        const { data: people, error: personError } = await personQuery.limit(51);
        if (personError) throw personError;
        if (needsPersonReview((people ?? []).map(person => ({ person_id: person.id })))) {
            return new Response(JSON.stringify({
                error: 'ambiguous_person',
                message: '일치하는 성도 정보가 여러 개이거나 확인이 필요합니다. 교회 관리자에게 계정 연결을 요청해 주세요.',
            }), { status: 409, headers: { ...corsHeaders, 'Content-Type': 'application/json' } });
        }
        let memberMatches: ReturnType<typeof toOnboardingMemberships> = [];
        if (people?.length) {
            const { data: affiliations, error: affiliationError } = await supabase
                .from('person_department_directory_read')
                .select('membership_id,legacy_member_directory_id,person_id,full_name,church_id,department_id,department_name,group_id,group_name,role_in_group,membership_state')
                .in('person_id', people.map(person => person.id))
                .eq('membership_state', 'current');
            if (affiliationError) throw affiliationError;
            // Only onboarding context is returned; department notes and family
            // details are never copied into the account setup response.
            memberMatches = toOnboardingMemberships(affiliations ?? []);
        }

        // 4. Return Success + Match Data
        return new Response(
            JSON.stringify({
                success: true,
                matched_members: memberMatches // Returns array of matches
            }),
            {
                headers: { ...corsHeaders, 'Content-Type': 'application/json' },
                status: 200
            }
        )

    } catch (error: any) {
        return new Response(
            JSON.stringify({ error: error.message || 'Server Error' }),
            {
                headers: { ...corsHeaders, 'Content-Type': 'application/json' },
                status: 400
            }
        )
    }
})
