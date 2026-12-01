#version 460
struct Entity {vec4 p;uvec4 m;};
layout(std430,binding=1) readonly buffer Visible {Entity e[];} v;
layout(location=0) out vec2 uv;
layout(location=1) flat out uint kind;
layout(location=2) flat out uint phase;
const vec2 q[6]=vec2[](vec2(-1,-1),vec2(1,-1),vec2(-1,1),vec2(-1,1),vec2(1,-1),vec2(1,1));
void main(){Entity a=v.e[gl_InstanceIndex];kind=a.m.x;phase=a.m.z & 1u;vec2 s=kind==1?vec2(.075,.035):kind==5||kind==6?vec2(.009,.028):kind==7?vec2(.011):kind==8?vec2(.009):kind==9?vec2(.028,.02):kind>=10?vec2(.021,.029):vec2(kind==4?.036:kind==3?.0495:.054,.04);vec2 p=q[gl_VertexIndex];uv=p*.5+.5;gl_Position=vec4(a.p.xy+p*s,0,1);}
