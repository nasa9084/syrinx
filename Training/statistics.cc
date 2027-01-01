// How often characters follow each other, and words are near each other, in many sentences.
// statistics <N> <T2,..,TN> <gain> <llr> <output> files...
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <cmath>
#include <string>
#include <vector>
#include <thread>
#include <fstream>
#include <iostream>
#include <sstream>
#include <algorithm>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <chrono>
using namespace std; typedef uint64_t u64;typedef uint32_t u32;typedef uint16_t u16;typedef uint8_t u8;typedef unsigned __int128 K;
static int N;static const int BITS=getenv("BITS")?atoi(getenv("BITS")):25;static const int SB=33,NT=4;
static u64 mix(u64 h){h^=h>>32;h*=0x9E3779B97F4A7C15ull;h^=h>>29;h*=0xBF58476D1CE4E5B9ull;h^=h>>32;return h;}
static u64 hk(K k){return mix((u64)k*0x9E3779B97F4A7C15ull^mix((u64)(k>>64)+0x1234567));}
struct __attribute__((packed)) E{K k;u32 c,n;}; // c count, S kept mass of children
struct Tab{vector<E> t;vector<float> S,p,den;vector<uint8_t> o,keep;u64 m,n=0;void init(int b){t.assign(1ull<<b,E{});m=(1ull<<b)-1;}void more(){S.assign(m+1,0);den.assign(m+1,0);p.assign(m+1,0);o.assign(m+1,0);keep.assign(m+1,0);}
 E*at(K k,u64 h){u64 q=(h>>3)&m;while(t[q].c&&t[q].k!=k)q=(q+1)&m;return &t[q];}};
static Tab tb[NT];
struct R{u32 c;float a,*den;float*S;uint8_t*keep;explicit operator bool()const{return c;}};
static int own(u16 c){return mix(c*77777ull+5)%NT;}
static R find(K k){u64 h=hk(k);u64 hi=k>>64;int bits=hi?128-__builtin_clzll(hi):64-__builtin_clzll((u64)k);int n=(bits-1)/16;Tab&t=tb[own((u16)(k>>(16*(n-1))))];E*e=t.at(k,h);u64 i=e-&t.t[0];return {e->c,(float)e->n,&t.den[i],&t.S[i],&t.keep[i]};}
struct F{const char*d;size_t n;};
template<class G>void lines(const vector<F>&fs,int w,int nw,G g){vector<u16>x;for(auto&f:fs){const char*p=f.d+f.n/nw*w,*e=w==nw-1?f.d+f.n:f.d+f.n/nw*(w+1);if(w)while(p<e&&p[-1]!='\n')p++;while(p<e){const char*z=(const char*)memchr(p,'\n',f.d+f.n-p);if(!z)z=f.d+f.n;x.clear();x.push_back(1);
 while(p<z){unsigned char c=*p;int n=c<0x80?1:c<0xe0?2:c<0xf0?3:4;if(p+n>z)break;u32 v=n==1?c:c&(0xff>>(n+1));for(int i=1;i<n;i++)v=v<<6|(p[i]&0x3f);if(n<4)x.push_back(v);p+=n;}x.push_back(2);p=z+1;g(x);}}}
static K key(const u16*p,int n){K k=n;for(int i=0;i<n;i++)k=k<<16|p[i];return k;} // order in the top
static int ord(K k){int n=0;K q=k;while(q>>16){q>>=16;n++;}return n;}
static K dropLast(K k,int n){return ((k>>(16*n))-1)<<(16*(n-1))|((k>>16)&((((K)1)<<(16*(n-1)))-1));}
static K dropFirst(K k,int n){return ((K)(n-1))<<(16*(n-1))|(k&((((K)1)<<(16*(n-1)))-1));}
static double KF=getenv("KF")?atof(getenv("KF")):1;static bool allkana(K k,int n){for(int i=0;i<n;i++,k>>=16){u32 c=(u16)k;if(c>=0x30a1&&c<=0x30fa||c>=0x4e00||c==0x3005)return false;}return true;}
static double Dc(double a){return a<1.5?.6*a:a<2.5?1.05:1.4;}static double tot;
static double P(K k,int n,bool kept){ // p of the last char given those before
 if(n==1){R e=find(k);return (e.a+.01)/(tot+100);}
 R h=find(dropLast(k,n));double q=P(dropFirst(k,n),n-1,kept);if(!h)return q;R e=find(k);double c=*h.den;if(c<=0)return q;double b=(c-*h.S)/c;if(b<1e-4)b=1e-4;return (e&&*e.keep?(e.a-Dc(e.a))/c:0)+b*q;}
struct Topic{u64 h;int end;};
static void dec(const char*p,const char*e,vector<u32>&o){while(p<e){unsigned char c=*p;int n=c<0x80?1:c<0xe0?2:c<0xf0?3:4;if(p+n>e)break;u32 v=n==1?c:c&(0xff>>(n+1));for(int i=1;i<n;i++)v=v<<6|(p[i]&0x3f);o.push_back(v);p+=n;}}
static int cls(u32 c){if(c>=0x3041&&c<=0x309f)return 0;if(c>=0x30a1&&c<=0x30ff)return 1;if((c>=0x4e00&&c<=0x9fff)||c==0x3005)return 2;if((c>=48&&c<58)||(c>=65&&c<91)||(c>=97&&c<123))return 3;return 4;}

static void topics(const vector<u32>&u,vector<Topic>&t){size_t i=0;while(i<u.size()){int k=cls(u[i]);size_t j=i+1;while(j<u.size()&&cls(u[j])==k)j++;
 auto H=[&](size_t a,size_t b){u64 h=1469598103934665603ull;for(size_t x=a;x<b;x++)h=(h^u[x])*1099511628211ull;return mix(h);};
 if(k==2){ if(j-i==1){u64 h=H(i,j); // verbs/adjectives: with the first kana of the ending
     t.push_back({h,(int)j});}
   else if(j-i==2)t.push_back({H(i,j),(int)j}); else for(size_t a=i;a+2<=j;a++)t.push_back({H(a,a+2),(int)a+2});}
 else if(k==1&&j-i>1)t.push_back({H(i,j),(int)j}); 
 i=j;}}

static u64 step(u64 h,u16 c){return mix(h*31+c+1);}
// A map from keys to small values that takes 1.13 times (bits of the mark + bits of the value) a key: a binary fuse filter.
// A key that is not in it is found by mistake once in 2^mark times
static void fuse(FILE*out,vector<pair<u64,u32>>&e,int FB,int VB){u64 n=e.size();int B=FB+VB;u32 sl=1u<<min(18,(int)floor(log((double)n)/log(3.33)+2.25));double sf=max(1.125,.875+.25*log(1e6)/log((double)n));u64 cap=n*sf;u64 sc=(cap+sl-1)/sl;sc=sc>2?sc-2:1;u64 al=(sc+2)*sl;
 auto pos=[&](u64 h,u64*q){q[0]=(u64)(((unsigned __int128)h*(sc*sl))>>64);q[1]=(q[0]+sl)^((h>>18)&(sl-1));q[2]=(q[0]+2ull*sl)^(h&(sl-1));};
 vector<u8> cn;vector<u32> xr;vector<u32> st;vector<pair<u32,u8>> od;u64 seed=1;for(;;seed++){cn.assign(al,0);xr.assign(al,0);od.clear();st.clear();u64 q[3];for(u64 i=0;i<n;i++){pos(mix(e[i].first+seed),q);for(int j=0;j<3;j++){if(cn[q[j]]<250)cn[q[j]]++;xr[q[j]]^=i;}}
  for(u64 i=0;i<al;i++)if(cn[i]==1)st.push_back(i);while(!st.empty()){u32 i=st.back();st.pop_back();if(cn[i]!=1)continue;u32 k=xr[i];pos(mix(e[k].first+seed),q);for(int j=0;j<3;j++){if(q[j]==i)od.push_back({k,(u8)j});cn[q[j]]--;xr[q[j]]^=k;if(cn[q[j]]==1)st.push_back(q[j]);}}
  if(od.size()==n)break;fprintf(stderr,"again %lu of %lu\n",od.size(),n);if(seed>20){fprintf(stderr,"same key twice?\n");exit(1);}}
 vector<u32> a(al);for(u64 i=n;i--;){u32 k=od[i].first;u64 h=mix(e[k].first+seed),q[3];pos(h,q);u32 v=((u32)(h>>20)&((1u<<FB)-1))<<VB|e[k].second;for(int j=0;j<3;j++)if(j!=od[i].second)v^=a[q[j]];a[q[od[i].second]]=v;}
 vector<u8> o((al*B+7)/8+8);for(u64 i=0;i<al;i++){u64 b=i*B;u64 w;memcpy(&w,&o[b/8],8);w|=(u64)a[i]<<(b%8);memcpy(&o[b/8],&w,8);}while(o.size()%8)o.push_back(0);
 u64 hd[6]={seed,sl,sc,(u64)FB,(u64)VB,o.size()};fwrite(hd,8,6,out);fwrite(o.data(),1,o.size(),out);fprintf(stderr,"%lu keys, %zu bytes\n",n,o.size());}
// Pairs of words that are near each other more or less often than by chance, and how much: log((seen + 1) / (expected + 1))
static void near(FILE*out,const vector<F>&fs,double llr,int FB){const u64 PB=31,UB=26;u16*C=(u16*)mmap(0,2ull<<PB,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANONYMOUS,-1,0);madvise(C,2ull<<PB,MADV_HUGEPAGE);vector<u32>U(1<<UB);
 auto par=[&](auto f){vector<thread> t;for(int i=0;i<NT;i++)t.emplace_back(f,i);for(auto&x:t)x.join();};
 auto each=[&](int w,auto g){vector<u32>a,b,x;vector<Topic>t;lines(fs,w,NT,[&](const vector<u16>&y){a.swap(b);b.assign(y.begin()+1,y.end()-1);if(b.empty())return;x.clear();size_t k=a.size()>60?a.size()-60:0;x.insert(x.end(),a.begin()+k,a.end());x.push_back('\n');int cut=x.size();x.insert(x.end(),b.begin(),b.end());t.clear();topics(x,t);g(t,cut);});};
 auto pk=[](u64 a,u64 b){return mix(min(a,b)*31+max(a,b));};u64 N=0,A=0;
 par([&](int w){u64 n=0,l=0,R[64]={0};int r=0;each(w,[&](vector<Topic>&t,int cut){for(size_t i=0;i<t.size();i++)if(t[i].end>cut){__atomic_fetch_add(&U[t[i].h>>(64-UB)],1,__ATOMIC_RELAXED);n++;for(size_t j=0;j<i;j++)if(t[i].end-t[j].end<=60&&t[i].h!=t[j].h){l++;u64 g=pk(t[i].h,t[j].h)>>(64-PB);if(C[R[r]]<65535)C[R[r]]++;R[r]=g;__builtin_prefetch(C+g,1);r=(r+1)&63;}}});__atomic_fetch_add(&N,n,0);__atomic_fetch_add(&A,l,0);});
 double f=2.0*A/N/N;auto E=[&](u64 a,u64 b){return f*U[a>>(64-UB)]*(double)U[b>>(64-UB)];};
 // those that may matter, counted exactly. Each thread has its part
 struct Q{u64 k;float e;u32 c;};vector<vector<Q>> pt(NT);
 auto G=[](double c,double e){return c*log(c/e)-(c-e);};
 par([&](int w){auto&p=pt[w];p.assign(1<<23,Q{0,0,0});u64 m=p.size()-1,n=0;auto grow=[&]{vector<Q> o(p.size()*2,Q{0,0,0});m=o.size()-1;for(auto&q:p)if(q.k){u64 i=(q.k>>4)&m;while(o[i].k)i=(i+1)&m;o[i]=q;}p.swap(o);};
  vector<u32>a,b,x;vector<Topic>t;lines(fs,0,1,[&](const vector<u16>&y){a.swap(b);b.assign(y.begin()+1,y.end()-1);if(b.empty())return;x.clear();size_t k=a.size()>60?a.size()-60:0;x.insert(x.end(),a.begin()+k,a.end());x.push_back('\n');int cut=x.size();x.insert(x.end(),b.begin(),b.end());t.clear();topics(x,t);
   for(size_t i=0;i<t.size();i++)if(t[i].end>cut)for(size_t j=0;j<i;j++)if(t[i].end-t[j].end<=60&&t[i].h!=t[j].h){u64 h=pk(t[i].h,t[j].h);if((h&(NT-1))!=(u64)w)continue;double c=C[h>>(64-PB)];if(c<2)continue;double e=E(t[i].h,t[j].h);if(c>e&&G(c,e)<llr)continue;if(c<=e&&G(.3*c,e)<llr)continue;
     u64 q=(h>>4)&m;while(p[q].k&&p[q].k!=h)q=(q+1)&m;if(!p[q].k){p[q]={h,(float)e,0};if(++n>m*2/3){grow();q=(h>>4)&m;while(p[q].k!=h)q=(q+1)&m;}}p[q].c++;}});});
 munmap(C,2ull<<PB);vector<pair<u64,u32>> e;u64 pos=0;const int VB=4;const double lo=-3,hi=7;/* 16 levels */for(auto&p:pt)for(auto&q:p)if(q.k&&G(q.c,q.e)>=llr){double z=log((q.c+1)/(q.e+1));if(fabs(z)<.3)continue;int v=max(0,min(15,(int)((z-lo)/(hi-lo)*16)));pos+=z>0;e.push_back({q.k,(u32)v});}
 fprintf(stderr,"%zu pairs, %lu of them more often\n",e.size(),pos);pt.clear();fuse(out,e,FB,VB);float cv[16];for(int i=0;i<16;i++)cv[i]=lo+(hi-lo)*(i+.5)/16;fwrite(cv,4,16,out);}
int main(int a,char**v){auto t0=chrono::steady_clock::now();auto T=[&]{return chrono::duration<double>(chrono::steady_clock::now()-t0).count();};
 N=atoi(v[1]);vector<double> th(10,1),gs;{stringstream s(v[2]);string x;int i=2;while(getline(s,x,','))th[i++]=atof(x.c_str());}{stringstream s(v[3]);string x;while(getline(s,x,','))gs.push_back(atof(x.c_str()));}
 vector<F> fs,gs2;/* before --: for the characters, after it: for the words near each other */bool second=false;for(int i=6;i<a;i++){if(!strcmp(v[i],"--")){second=true;continue;}int f=open(v[i],O_RDONLY);struct stat s;fstat(f,&s);(second?gs2:fs).push_back({(const char*)mmap(0,s.st_size,PROT_READ,MAP_PRIVATE,f,0),(size_t)s.st_size});}if(!second)gs2=fs;
 auto par=[&](auto f){vector<thread> t;for(int i=0;i<NT;i++)t.emplace_back(f,i);for(auto&x:t)x.join();};
 const char*cache=getenv("CACHE");if(FILE*f=cache?fopen(cache,"rb"):0){fclose(f);par([&](int w){tb[w].init(BITS);FILE*f=fopen(cache,"rb");fseek(f,w*(sizeof(E)<<BITS),SEEK_SET);fread(tb[w].t.data(),sizeof(E),1ull<<BITS,f);fclose(f);});}else{
 uint8_t*sk=(uint8_t*)mmap(0,1ull<<SB,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANONYMOUS,-1,0);madvise(sk,1ull<<SB,MADV_HUGEPAGE);
 
 par([&](int w){u64 R[64];int r=0;for(auto&x:R)x=0;lines(fs,w,NT,[&](const vector<u16>&x){for(size_t i=0;i<x.size();i++){K k=0;for(int n=1;n<=N&&i+n<=x.size();n++){k=k<<16|x[i+n-1];if(n<2)continue;u64 h=hk(k|((K)n<<(16*n)))>>(64-SB);u64 o=R[r];if(sk[o]<127)sk[o]++;R[r]=h;__builtin_prefetch(sk+h,1);r=(r+1)&63;}}});for(u64 o:R)if(sk[o]<127)sk[o]++;});
 fprintf(stderr,"sketch %.0fs\n",T());
 par([&](int w){tb[w].init(BITS);pair<K,u64> Q[64]={};int r=0;auto put=[&](const pair<K,u64>&o){E*e=tb[w].at(o.first,o.second);if(!e->c){if(++tb[w].n>tb[w].m*9/10){fprintf(stderr,"full\n");exit(1);}e->k=o.first;}e->c++;e->n+=(o.second>>1)&1;};lines(fs,0,1,[&](const vector<u16>&x){for(int ps=0;ps<2;ps++)for(size_t i=0;i<x.size();i++){if(own(x[i])!=w)continue;K k=0;for(int n=1;n<=N&&i+n<=x.size();n++){k=k<<16|x[i+n-1];K kk=k|((K)n<<(16*n));u64 h=hk(kk);if(!ps){if(n>1)__builtin_prefetch(sk+(h>>(64-SB)));if(n<N&&i>0){K g=((K)x[i-1]<<(16*n))|k;__builtin_prefetch(sk+(hk(g|((K)(n+1)<<(16*(n+1))))>>(64-SB)),1);}continue;}if(n>1&&(sk[h>>(64-SB)]&127)<min(127.,th[n]))break;bool nw=false;if(n<N&&i>0){K g=((K)x[i-1]<<(16*n))|k;u64 z=hk(g|((K)(n+1)<<(16*(n+1))))>>(64-SB);if(!(sk[z]&128)){sk[z]|=128;nw=true;}}else nw=true;auto o=Q[r];if(o.second)put(o);Q[r]={kk,(h|3)^(nw?0:2)};__builtin_prefetch(&tb[w].t[(h>>3)&tb[w].m],1);r=(r+1)&63;}}});for(auto&o:Q)if(o.second)put(o);});
 munmap(sk,1ull<<SB);fprintf(stderr,"count %.0fs\n",T());
 if(cache){FILE*f=fopen(cache,"wb");for(auto&t:tb)fwrite(t.t.data(),sizeof(E),t.t.size(),f);fclose(f);}}
 vector<u64> cn(10);tot=0;for(auto&t:tb){t.more();for(u64 i=0;i<=t.m;i++)if(u32 c=t.t[i].c){int n=ord(t.t[i].k);t.o[i]=n;t.keep[i]=n==1||c>=th[n];if(n==1)tot+=t.t[i].n;cn[n]+=t.keep[i];}}
 for(int n=1;n<=N;n++)fprintf(stderr,"%d:%lu ",n,cn[n]);
 auto addf=[](float*f,float x){u32 a,b;float o;do{memcpy(&a,f,4);memcpy(&o,&a,4);o+=x;memcpy(&b,&o,4);}while(!__atomic_compare_exchange_n((u32*)f,&a,b,false,__ATOMIC_RELAXED,__ATOMIC_RELAXED));};
 par([&](int w){auto&t=tb[w];for(u64 i=0;i<=t.m;i++)if(t.t[i].c)t.den[i]=.9f*t.t[i].c;});
 par([&](int w){auto&t=tb[w];for(u64 i=0;i<=t.m;i++)if(t.t[i].c&&t.o[i]>1){R h=find(dropLast(t.t[i].k,t.o[i]));if(h)addf(h.den,t.t[i].n-.9f*t.t[i].c);}});
 auto sums=[&]{par([&](int w){fill(tb[w].S.begin(),tb[w].S.end(),0.f);});par([&](int w){auto&t=tb[w];for(u64 i=0;i<=t.m;i++)if(t.keep[i]&&t.o[i]>1){R h=find(dropLast(t.t[i].k,t.o[i]));if(h){addf(h.S,t.t[i].n-Dc(t.t[i].n));}}});};
 sums();fprintf(stderr,"sums %.0fs\n",T());
 par([&](int w){auto&t=tb[w];for(u64 i=0;i<=t.m;i++)if(t.keep[i]&&t.o[i]>1){K k=t.t[i].k;int n=t.o[i];double p=P(k,n,true),q=P(dropFirst(k,n),n-1,true);R h=find(dropLast(k,n));double b=h?max(1e-4,(*h.den-*h.S)/(double)*h.den):1;t.p[i]=(allkana(k,n)?KF:1)*t.t[i].c*fabs(log(p/max(b*q,1e-12)));}});
 fprintf(stderr,"gains %.0fs\n",T());

 double gain=gs[0],llr=atof(v[4]);
 for(auto&t:tb)for(u64 i=0;i<=t.m;i++)if(t.t[i].c){int n=t.o[i];t.keep[i]=n==1||(t.t[i].c>=th[n]&&t.p[i]>=gain);}
 sums();
 struct Ent{u64 h;float p,b;};vector<vector<Ent>> parts(NT);
 par([&](int w){auto&t=tb[w];for(u64 i=0;i<=t.m;i++)if(t.t[i].c&&(t.keep[i]||t.S[i]>0)){K k=t.t[i].k;int n=t.o[i];u64 h=0;K q=k;for(int j=0;j<n;j++,q>>=16)h=step(h,(u16)q);
   float b=t.S[i]>0?(float)log10(max(1e-4,(t.den[i]-t.S[i])/(double)t.den[i])):0;parts[w].push_back({h,(float)log10(P(k,n,true)),b});}});
 for(auto&t:tb){t=Tab{};}
 FILE*out=fopen(v[5],"wb");u32 magic=0x53544154,ver=1;fwrite(&magic,4,1,out);fwrite(&ver,4,1,out);
 int QB=getenv("QB")?atoi(getenv("QB")):10,FB=getenv("FB")?atoi(getenv("FB")):12;
 // codes: without what follows, p alone; else p and b
 int ps=QB==10?128:64,pc=QB==10?56:24,bc=QB==10?16:8;vector<float> cp(1<<QB),cb(1<<QB);
 const double P0=-6.5,B0=QB==10?-2.4:-2.0;
 for(int i=0;i<ps;i++)cp[i]=P0*(1-(i+.5)/ps);for(int i=0;i<pc;i++)for(int j=0;j<bc;j++){cp[ps+i*bc+j]=P0*(1-(i+.5)/pc);cb[ps+i*bc+j]=B0*(1-(j+.5)/bc);}
 {vector<pair<u64,u32>> e;for(auto&p:parts)for(auto&x:p){auto q=[](double v,double lo,int n){int i=(int)((1-v/lo)*n);return max(0,min(n-1,i));};u32 code=x.b==0?q(x.p,P0,ps):ps+q(x.p,P0,pc)*bc+q(x.b,B0,bc);e.push_back({x.h,code});}
  parts.clear();parts.shrink_to_fit();fuse(out,e,FB,QB);}
 fwrite(cp.data(),4,cp.size(),out);fwrite(cb.data(),4,cb.size(),out);fprintf(stderr,"n-grams written %.0fs\n",T());
 near(out,gs2,llr,getenv("NB")?atoi(getenv("NB")):10);fprintf(stderr,"%ld bytes %.0fs\n",ftell(out),T());fclose(out);
}
