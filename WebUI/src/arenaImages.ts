// Arena images published on https://www.reachthefinals.com/roadmap.
const images: Record<string, string> = {
  'bernal': '976f6419-4d01-4266-b13d-13b357207e1e/T_UI_LoadingScreen_Bernal_Default_Afternoon.png',
  'fangwai city': 'c56a6f7c-46da-4c48-a026-7788baddb3a3/T_UI_LoadingScreen_BayCity_default_afternoon.png',
  'fortune stadium': '3b107929-5a79-45a4-8c4c-038bdb7f58d0/T_Fortune_Stadium_Default_Afternoon.png',
  'galaxy estates': '6cbd8761-fef7-42cb-9b42-6330410b8bf9/T_Default_Space_Afternoon.png',
  'kyoto': 'fb6b5dc4-03c8-427a-8428-c613b0b88869/T_UI_LoadingScreen_Kyoto_Default_Afternoon.png',
  'las vegas': 'ad20ad25-23c6-43bd-b03d-fe21d0c482f3/T_UI_LoadingScreen_LasVegas_Default_Night.png',
  'las vegas stadium': 'b279585e-df60-44d9-ac70-c5ff03305860/T_UI_LoadingScreen_LasVegas02_Afternoon.png',
  'monaco': 'dbc89fb6-4d7d-47fd-a108-bb4bc766721a/T_Monaco_Default_Afternoon.png',
  'nozomi/citadel': '8b598ec7-a4c6-439d-b9a5-c4243492c361/T_UI_LoadingScreen_Arena04_Afternoon.png',
  'seoul': '436b7332-4804-4b04-a82a-631ba39300c2/T_Seoul_Default_Afternoon.png',
  'skyway stadium': 'ed390beb-8af5-4755-8456-3ce3927e09bf/T_UI_LoadingScreen_Skyway_Default_Afternnoon.png',
  'starlight hollow': '735b296e-de40-45cb-84d8-122b33848e2b/T_UI_LoadingScreen_TdmForest_Default_Village_Afternoon.png',
  'sys$horizon': '058ba546-5283-4bf2-aaed-a0b9b1ba4893/T_Arena02_Default_Afternoon.png',
};

export function arenaImage(map: string | undefined): string | undefined {
  const name = map?.toLowerCase().trim().replace(/^kyoto 1568$/, 'kyoto').replace(/^sys horizon$/, 'sys$horizon')
    .replace(/^nozomi\s*[/–-]\s*citadel$/, 'nozomi/citadel');
  const path = name && images[name];
  return path ? 'https://images.squarespace-cdn.com/content/62d66fa29e72c560f8efc020/' + path + '?format=750w' : undefined;
}
