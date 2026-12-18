// clang++ -std=c++17 -Ofast -march=native frame.cpp -o /tmp/waves
#include <cstdlib>
#include <cstdio>
#include <algorithm>
#include <cmath>
#include <vector>
using namespace std;
using float3 = float __attribute__((ext_vector_type(3)));
#define V(r,g,b) ((float3){r##f,g##f,b##f})
#include "../../iOS/App/Ocean.h"
int main(int argc,char** argv) {
    if (argc!=6) return 1;
    int w=atoi(argv[1]),h=atoi(argv[2]),start=atoi(argv[3]), end=atoi(argv[4]);
    vector<unsigned char> out(w*h*3);
    for(int i=start;i<end;i++) {
        float t=i/24.f, p=atof(argv[5]);
        if (p<0.f) p=dive::ramp(3.9f,5.6f,t)+dive::ramp(8.9f,10.6f,t)+dive::ramp(13.9f,15.6f,t);
        for(int j=0;j<h;j++)for(int k=0;k<w;k++){
            auto c=dive::ocean((k+.5f-w*.5f)/h,(j+.5f)/h,t,p,0.f);
            for(int m=0;m<3;m++)out[(j*w+k)*3+m]=round(dive::sat(c[m])*255);
        }
        fwrite(out.data(),1,out.size(),stdout);
    }
}
