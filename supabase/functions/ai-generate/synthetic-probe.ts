// This fixture contains no database content. Caller text/config is never forwarded.
export function syntheticMemoProbe(url: string, isMaster: boolean, marker: string | null) {
  if (url !== 'https://eftdfxmdiefdduksdpwg.supabase.co' || !isMaster || marker !== 'memo-v1') return null;
  return {
    model: 'gemini-2.5-flash',
    contents: [{parts: [{text: `가상의 소그룹 메모를 분석하세요. 실제 사람이 아닌 테스트 데이터입니다.
조원 명단: ["가상하늘", "가상바다"]
각 사람 이름을 정확히 사용하고 기도 내용을 보존하세요.
JSON만 반환: {"matches":[{"name":"이름","prayer":"내용"}]}
메모: 하늘이는 이번 주 가상 면접에 평안이 있기를 원합니다. 바다는 가상 시험을 준비하며 집중력을 위해 기도합니다.`}]}],
    generationConfig: {
      temperature: 0.1,
      maxOutputTokens: 1024,
      responseSchema: {type: 'OBJECT', properties: {matches: {type: 'ARRAY', items: {
        type: 'OBJECT', properties: {name: {type: 'STRING', enum: ['가상하늘', '가상바다']}, prayer: {type: 'STRING'}}, required: ['name', 'prayer'],
      }}}, required: ['matches']},
    },
  };
}
