// Scene shared by the iOS Metal effect and the offline preview renderer.
// Coordinates are in viewport heights, looking out from a low camera over water.
#pragma once
namespace dive {
inline float sat(float x) { return min(1.f, max(0.f, x)); }
inline float ramp(float a, float b, float v) {
    float z = sat((v-a)/(b-a));
    return z*z*(3.f - 2.f*z);
}
inline float blend(float a,float b,float t){return a+(b-a)*t;}
inline float3 blend(float3 a,float3 b,float t){return a+(b-a)*t;}
inline float hash(float x,float y) {
    unsigned int z=static_cast<unsigned int>(static_cast<int>(x))*0x8da6b343u ^
                   static_cast<unsigned int>(static_cast<int>(y))*0xd8163841u;
    z ^= z>>16; z*=0x7feb352du; z ^= z>>15;
    return float(z & 65535u)/65535.f;
}
inline float noise(float x,float y) {
    float i=floor(x), j=floor(y), u=x-i,v=y-j;
    u*=u*(3.f-2.f*u); v*=v*(3.f-2.f*v);
    return blend(blend(hash(i,j),hash(i+1,j),u),blend(hash(i,j+1),hash(i+1,j+1),u),v);
}
inline float3 hues(float p, float3 a,float3 b,float3 c,float3 d) {
    return blend(blend(a,b,sat(p)),blend(c,d,sat(p-2.f)),sat(p-1.f));
}
inline float3 ocean(float x,float y,float t,float p,float energy) {
    float night=ramp(2.f,3.f,p), gold=1.f-sat(abs(p-1.f)), rose=1.f-sat(abs(p-2.f));
    float3 zenith=hues(p,V(.45,.72,.96),V(.72,.74,.83),V(.57,.50,.80),V(.026,.036,.115));
    float3 mist=hues(p,V(.97,.967,.89),V(1.,.83,.61),V(1.,.68,.66),V(.25,.30,.54));
    float3 deep=hues(p,V(.012,.205,.327),V(.075,.212,.27),V(.112,.081,.25),V(.009,.022,.077));
    float3 marine=hues(p,V(.08,.68,.735),V(.27,.60,.60),V(.47,.36,.63),V(.105,.32,.50));
    float3 light=hues(p,V(.97,1.,1.),V(1.,.79,.37),V(1.,.65,.45),V(.68,.84,1.));
    float3 gleam=blend(V(1.,1.,1.),light,.23f+.27f*night);
    float horizon=.474f+.004f*sin(t*.57f)+.011f*energy;
    float sx=.112f-.21f*gold+.025f*sin(.23f*t+p);
    float sy=horizon-(.078f-.054f*gold-.046f*rose+.039f*night);
    float dx=x-sx, dy=y-sy, dist=sqrt(dx*dx+dy*dy);
    float sunRadius=.020f+.006f*gold+.004f*rose-.004f*night;
    float flare=1.f/(1.f+155.f*dist*dist);
    float3 sky=blend(zenith,mist,ramp(-.06f,horizon+.06f,y));
    float u=x*5.f-t*.018f+.23f*p,v=y*16.f+.36f*u;
    float haze=noise(u,v)*.52f+noise(u*2.2f,v*2.3f)*.26f+noise(u*5.f,v*4.8f)*.14f+noise(u*9.f,v*11.f)*.08f;
    sky=blend(sky,blend(V(1.,1.,1.),gleam,night),ramp(.40f,.70f,haze)*(.49f-.40f*night)*ramp(.03f,.32f,y));
    sky=blend(sky,light,flare*(.32f+.45f*gold+.3f*rose));
    sky=blend(sky, light, (.17f+.35f*gold+.25f*rose+.22f*night)*flare*flare);
    sky+=light*flare*flare*(.015f+.055f*gold+.025f*rose);
    sky=blend(sky,blend(V(1.,1.,1.),gleam,night),.25f/(1.f+1900.f*dist*dist));
    sky=blend(sky,blend(V(1.,1.,1.),gleam,night),1.f-ramp(sunRadius-.001f,sunRadius+.0022f,dist));
    if(night>0.f) {
        float a=x*52.f+.009f*t,b=y*52.f,k=hash(floor(a),floor(b));
        float f=a-floor(a)-.5f,g=b-floor(b)-.5f;
        sky+=V(.85,.91,1.)*(night*ramp(.89f,1.f,k)*(1.f-ramp(.0f,.004f+.019f*hash(floor(b),floor(a)),f*f+g*g))*(.48f+.27f*sin(t*1.5f+180.f*k)));
    }
    // A distant flock arcs through the light, out of view after dark.
    if (y>.28f && y<.435f && night<1.f) {
        for (int k=0;k<5;k++) {
            float j=float(k), xx=x-.06f+.035f*j-.086f*sin(.19f*t+.73f*p);
            float yy=y-.368f+.022f*sin(2.2f*j)+.012f*cos(.52f*t+.73f*j)+.003f*j;
            float span=.0072f+.0038f*cos(8.f*j);
            float f=abs(xx)/span;
            float wing=yy+span*f*(.50f-.36f*f+.31f*sin(3.8f*t+j*2.f));
            float stroke=(1.f-ramp(.00014f,.00132f,abs(wing)))*(1.f-ramp(.48f,1.f,f));
            sky=blend(sky,deep,stroke*(.82f-.07f*j)*(1.f-night));
        }
    }
    t*=.29f;
    float h=y-horizon;
    if(h<-.012f) return sky;
    // Perspective projection. Two oblique trains of swell refract the short waves.
    float depth=1.f/(max(0.f,h)+.043f);
    float a=x*depth*3.2f, b=depth*1.78f;
    float sway=sin(.82f*a+1.3f*b+t*1.75f)+.68f*sin(.55f*a-1.8f*b-t*2.f);
    b+=sway*(.13f+.08f*energy)+.04f*sin(3.f*a+1.7f*t);
    float X=a+.14f*t,Z=b+.82f*t;
    float coarse=noise(X*1.35f,Z*2.f);
    float mid=noise(X*3.4f+.36f*coarse,Z*4.f+coarse*.9f+t*.44f);
    float detail=noise(X*7.6f+mid,Z*10.4f+mid*2.f+t*1.62f);
    float fine=noise(X*18.f+detail,Z*20.f+detail+t*2.55f);
    float chop=.46f*coarse+.29f*mid+.165f*detail+.085f*fine;
    float clarity=ramp(.0f,.16f,h);
    float slope=(chop-.5f)*3.8f+.26f*sway;
    float ridge=ramp(.1f,.97f,slope);
    float3 water=blend(deep,marine,.15f+.44f*sat(.52f+.29f*sway-.47f*slope));
    float3 reflected=blend(mist,zenith,sat(h*1.6f));
    water=blend(water,reflected,.17f+.58f*ridge+.18f*(1.f-clarity));
    water=blend(water,deep,ramp(.25f,.59f,h)*.47f);
    float shine=dx/(.031f+.22f*h);
    float path=1.f/(1.f+shine*shine);
    float glint=ramp(.58f,.84f,mid*.31f+detail*.39f+fine*.3f);
    float brightness=(.065f+.90f*path)*(.85f+.24f*energy);
    water+=light*brightness*(.18f+glint*.56f+.14f*ridge);
    water+=gleam*glint*glint*(path*1.65f+.15f)*(1.f-.19f*night);
    water=blend(water,mist,(1.f-ramp(-.025f,.097f,h))*.83f);
    water=blend(water,gleam,(1.f-clarity)*path*.67f);
    // Near-field sea spray. Projected glints soften out of focus along the lower edge.
    float defocus=ramp(.225f,.47f,h);
    water=blend(water,blend(deep,marine,.22f+.12f*sway)+light*(.15f*path),defocus*.73f);
    if (h>.10f) {
        for(int i=0;i<3;i++){
            float scale=22.f-5.6f*float(i);
            float fx=x*scale+.20f*sin(t+2.f*y)+float(i)*.73f;
            float fy=h*scale*1.7f-.28f*t+4.f*float(i);
            float seed=hash(floor(fx)+448.f,floor(fy));
            float q=fx-floor(fx)-.5f, r=fy-floor(fy)-.5f;
            float radius=(.06f+.29f*defocus)*(.52f+.48f*sin(seed*120.f+3.2f*t));
            float fade=ramp(.12f,.32f,h)*ramp(.58f,.94f,seed)*(.28f+.56f*path);
            float disk=1.f-ramp(.08f,.4f,abs(q)) /* bounded cell */;
            disk*=1.f-ramp(.16f,.48f,abs(r));
            disk*=1.f-ramp(radius*.57f,radius+.045f,sqrt(q*q+r*r));
            water+=gleam*(disk*fade*max(.0f,radius)*2.55f);
        }
    }
    return blend(sky,water,ramp(-.005f,.008f,h));
}
}
