import { serve } from "https://deno.land/std@0.168.0/http/server.ts"
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.89.0"

const corsHeaders = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

interface RequestBody {
    phone?: string;
    purpose?: 'admin_upgrade';
}

serve(async (req) => {
    if (req.method === 'OPTIONS') {
        return new Response('ok', { headers: corsHeaders })
    }

    if (Deno.env.get('SUPABASE_URL') === 'https://eftdfxmdiefdduksdpwg.supabase.co') {
        return new Response(JSON.stringify({ error: 'development_delivery_disabled' }), { status: 503, headers: corsHeaders });
    }
    if (req.method !== 'POST') return new Response(null, { status: 405, headers: corsHeaders });
    try {
        const supabase = createClient(
            Deno.env.get('SUPABASE_URL') ?? '',
            Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
        )

        const body: RequestBody = await req.json();
        const { phone } = body;

        if (!phone) {
            throw new Error('전화번호가 필요합니다.');
        }

        const cleanPhone = (phone as string).replace(/-/g, '').trim();

        if (!/^01[0-9]{8,9}$/.test(cleanPhone)) {
            throw new Error('유효하지 않은 전화번호입니다.');
        }

        // Bind every verification code to the authenticated requester.
        const authHeader = req.headers.get('Authorization');
        let userId = null;
        if (authHeader) {
            const token = authHeader.replace('Bearer ', '');
            const { data: { user } } = await supabase.auth.getUser(token);
            userId = user?.id;
        }

        if (!userId) {
            return new Response(JSON.stringify({ error: 'authentication_required' }), { status: 401, headers: corsHeaders });
        }

        // Do not disclose account existence before proving ownership of this phone.

        // 3. Generate Code
        const random = crypto.getRandomValues(new Uint32Array(1))[0];
        const code = (100000 + (random % 900000)).toString();

        // 4. Store Verification Code
        const expiresAt = new Date(Date.now() + 3 * 60 * 1000).toISOString();

        const { error: dbError } = await supabase
            .from('phone_verifications')
            .upsert({
                phone: cleanPhone,
                user_id: userId,
                failed_attempts: 0,
                code: code,
                expires_at: expiresAt,
                is_verified: false,
                updated_at: new Date().toISOString()
            }, { onConflict: 'phone' });

        if (dbError) throw dbError;

        // 5. Send Actual SMS (Skip for test number)
        let smsSent = false;
        {
            try {
                const apiKey = Deno.env.get('SMS_API_KEY');
                const apiSecret = Deno.env.get('SMS_API_SECRET');
                const fromNumber = Deno.env.get('SMS_SENDER_NUMBER');

                if (apiKey && apiSecret && fromNumber) {
                    const date = new Date().toISOString();
                    const salt = Math.random().toString(36).substring(2, 15);
                    const authMessage = date + salt;
                    const encoder = new TextEncoder();
                    const keyData = encoder.encode(apiSecret);
                    const messageData = encoder.encode(authMessage);

                    const cryptoKey = await crypto.subtle.importKey(
                        "raw",
                        keyData,
                        { name: "HMAC", hash: "SHA-256" },
                        false,
                        ["sign"]
                    );
                    const signatureBuffer = await crypto.subtle.sign(
                        "HMAC",
                        cryptoKey,
                        messageData
                    );
                    const signature = Array.from(new Uint8Array(signatureBuffer))
                        .map(b => b.toString(16).padStart(2, '0'))
                        .join('');

                    const authHeader = `HMAC-SHA256 apiKey=${apiKey}, date=${date}, salt=${salt}, signature=${signature}`;

                    const smsResponse = await fetch('https://api.solapi.com/messages/v4/send', {
                        method: 'POST',
                        headers: {
                            'Authorization': authHeader,
                            'Content-Type': 'application/json',
                        },
                        body: JSON.stringify({
                            message: {
                                to: cleanPhone,
                                from: fromNumber,
                                text: `[그루] 인증번호 [${code}]를 입력해주세요.`,
                                type: 'SMS'
                            }
                        })
                    });

                    if (!smsResponse.ok) {
                        const errorRes = await smsResponse.json();
                        throw new Error(errorRes.errorMessage || 'SMS 발송 실패');
                    }
                    smsSent = true;
                } else {
                    throw new Error('문자 발송 설정이 준비되지 않았습니다. 관리자에게 문의해 주세요.');
                }
            } catch (smsError: any) {
                console.error('[SMS ERROR] Provider request failed');
                throw new Error('인증 문자 발송에 실패했습니다. 잠시 후 다시 시도해 주세요.');
            }
        }

        return new Response(
            JSON.stringify({
                success: true,
                message: smsSent ? 'Verification code sent' : 'Verification code logged (Development Mode)',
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
