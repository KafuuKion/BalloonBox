#include <libheif/heif.h>
#include <libheif/heif_properties.h>
#include <libheif/heif_items.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <limits.h>
#include <unistd.h>
#include <string.h>

#define MEDIA_ICC "application/vnd.balloonbox.source-icc"
static const char* bridge_plugin;
static void validate(int condition,const char *message){
    if(!condition){fprintf(stderr,"%s\n",message);exit(2);}
}
static void check(const char *op,struct heif_error e){
    if(e.code!=heif_error_Ok){
        fprintf(stderr,"%s: %d/%d %s\n",op,e.code,e.subcode,e.message);exit(1);
    }
}
static uint8_t *load(const char *root,const char *name,size_t *len){
    char path[4096];
    int count=snprintf(path,sizeof path,"%s/%s",root,name);
    validate(count>0 && count<(int)sizeof path,"bad input path");
    FILE *f=fopen(path,"rb");validate(f!=NULL,"unable to read prepared layer");
    validate(fseek(f,0,SEEK_END)==0,"seek error");
    long n=ftell(f);validate(n>0,"empty layer");
    rewind(f);
    uint8_t *data=malloc((size_t)n);validate(data!=NULL,"cannot allocate layer");
    validate(fread(data,1,(size_t)n,f)==(size_t)n,"short prepared layer");
    fclose(f);*len=(size_t)n;return data;
}
static uint8_t *capture_tiff(const struct heif_image_handle *image,size_t *len) {
    heif_item_id id;
    int count=heif_image_handle_get_number_of_metadata_blocks(image,"Exif");
    *len=0;
    if(count==0) return NULL;
    validate(count==1 && heif_image_handle_get_list_of_metadata_block_IDs(image,"Exif",&id,1)==1,
             "ambiguous capture EXIF");
    size_t n=heif_image_handle_get_metadata_size(image,id);
    validate(n>=12,"truncated capture EXIF");
    uint8_t *raw=malloc(n);validate(raw!=NULL,"cannot allocate capture EXIF");
    check("read capture EXIF",heif_image_handle_get_metadata(image,id,raw));
    size_t offset=(size_t)raw[0]<<24 | (size_t)raw[1]<<16 | (size_t)raw[2]<<8 | raw[3];
    validate(offset<=n-12,"invalid capture TIFF offset");
    offset+=4;*len=n-offset;
    memmove(raw,raw+offset,*len);return raw;
}
static void extract_capture(const char *source,const char *target) {
    struct heif_context *ctx=heif_context_alloc();
    validate(ctx!=NULL,"cannot open source");
    check("read background photo",heif_context_read_from_file(ctx,source,NULL));
    struct heif_image_handle *primary=NULL;
    check("read background primary image",heif_context_get_primary_image_handle(ctx,&primary));
    size_t n;uint8_t *tiff=capture_tiff(primary,&n);
    if(tiff) {
        FILE *f=fopen(target,"wb");
        validate(f!=NULL && fwrite(tiff,1,n,f)==n && fclose(f)==0,"cannot stage source TIFF");
    }
    free(tiff);heif_image_handle_release(primary);heif_context_free(ctx);
}
static uint8_t *staged_capture(const char *root,size_t *len) {
    char path[4096];
    int n=snprintf(path,sizeof path,"%s/render-exif.tiff",root);
    validate(n>0 && n<(int)sizeof path,"invalid capture path");
    if(access(path,F_OK)!=0){*len=0;return NULL;}
    return load(root,"render-exif.tiff",len);
}
static const enum heif_channel palette[]={heif_channel_Cr,heif_channel_Y,heif_channel_Cb};
static const enum heif_channel yuv_planes[]={heif_channel_Y,heif_channel_Cb,heif_channel_Cr};
static size_t color_offset(int main10,int w,int h,int plane,int x,int y){
    if(!main10) return ((size_t)y*w+x)*6+plane*2;
    if(!plane) return ((size_t)y*w+x)*2;
    return ((size_t)w*h+(size_t)(plane-1)*(w/2)*(h/2)+(size_t)y*(w/2)+x)*2;
}
static struct heif_image_handle *encode_color(struct heif_context *ctx,struct heif_encoder *enc,
                               const uint8_t *pixels,int w,int h,int main10) {
    struct heif_image *img=NULL;struct heif_image_handle *output=NULL;
    struct heif_color_profile_nclx *nclx=heif_nclx_color_profile_alloc();
    struct heif_encoding_options *opts=heif_encoding_options_alloc();
    validate(nclx && opts,"unable to create encoding options");
    check("output primaries",heif_nclx_color_profile_set_color_primaries(nclx,main10?9:12));
    check("PQ transfer",heif_nclx_color_profile_set_transfer_characteristics(nclx,16));
    check("output matrix",heif_nclx_color_profile_set_matrix_coefficients(nclx,main10?9:0));
    nclx->full_range_flag=!main10;
    opts->output_nclx_profile=nclx;
    opts->save_alpha_channel=0;
    check("create HDR10 source",heif_image_create(w,h,heif_colorspace_YCbCr,main10?heif_chroma_420:heif_chroma_444,&img));
    check("attach public NCLX",heif_image_set_nclx_color_profile(img,nclx));
    for(int c=0;c<3;c++){
        const enum heif_channel channel=main10?yuv_planes[c]:palette[c];
        const int pw=main10 && c?w/2:w,ph=main10 && c?h/2:h;
        check("add 10-bit plane",heif_image_add_plane(img,channel,pw,ph,10));
        size_t stride=0;
        uint8_t *bytes=heif_image_get_plane2(img,channel,&stride);
        validate(bytes && stride>=2*(size_t)pw,"missing input plane");
        for(int y=0;y<ph;y++){
            uint16_t *d=(uint16_t*)(bytes+y*stride);
            for(int x=0;x<pw;x++){
                size_t i=color_offset(main10,w,h,c,x,y);
                d[x]=(uint16_t)pixels[i] | (uint16_t)pixels[i+1]<<8;
                validate(d[x]<=1023,"not RGB10");
            }
        }
    }
    check("encode selected HDR10 profile",heif_context_encode_image(ctx,img,enc,opts,&output));
    heif_image_release(img);heif_encoding_options_free(opts);heif_nclx_color_profile_free(nclx);
    return output;
}
static struct heif_image_handle *encode_depth(struct heif_context *ctx,struct heif_encoder *enc,
                               const uint8_t *depth,int w,int h) {
    struct heif_image *img=NULL;struct heif_image_handle *out=NULL;
    check("create authored depth plane",heif_image_create(w,h,heif_colorspace_monochrome,heif_chroma_monochrome,&img));
    check("allocate 8-bit depth",heif_image_add_plane(img,heif_channel_Y,w,h,8));
    size_t stride=0;uint8_t *to=heif_image_get_plane2(img,heif_channel_Y,&stride);
    validate(to && stride>=(size_t)w,"no writable depth plane");
    for(int y=0;y<h;y++) memcpy(to+y*stride,depth+(size_t)y*w,w);
    check("encode real disparity losslessly",heif_context_encode_image(ctx,img,enc,NULL,&out));
    heif_image_release(img);return out;
}
static void write_archive(const char *root,const char *file,int w,int h,int dw,int dh,int color_quality,int main10) {
    const heif_plugin_info *plugin=NULL;
    check("load official x265 bridge",heif_load_plugin(bridge_plugin,&plugin));
    struct heif_context *ctx=heif_context_alloc();
    validate(ctx!=NULL,"cannot allocate container");
    struct heif_encoder *enc=NULL;
    check("HEVC encoder",heif_context_get_encoder_for_format(ctx,heif_compression_HEVC,&enc));
    check("set export chroma",heif_encoder_set_parameter_string(enc,"chroma",main10?"420":"444"));
    if(main10) {
        // Official plugin defaults to an intra-only profile. An ordinary
        // Main10 SPS still holds one self-contained IDR still in this container.
        check("choose normal Main10 profile",heif_encoder_set_parameter_string(enc,"x265:keyint","250"));
        check("include VPS/SPS/PPS with the IDR",heif_encoder_set_parameter_string(enc,"x265:repeat-headers","1"));
        check("no B-frame delay",heif_encoder_set_parameter_string(enc,"x265:bframes","0"));
        check("signal left chroma sample position",heif_encoder_set_parameter_string(enc,"x265:chromaloc","0"));
    }
    check("set reference speed",heif_encoder_set_parameter_string(enc,"preset","ultrafast"));
    check("limit x265 pools",heif_encoder_set_parameter_string(enc,"x265:pools","none"));
    check("limit frame threads",heif_encoder_set_parameter_string(enc,"x265:frame-threads","2"));
    if(color_quality<0) check("preserve prepared HDR codes",heif_encoder_set_lossless(enc,1));
    else {
        check("select lossy HEVC color encoding",heif_encoder_set_lossless(enc,0));
        check("apply HEIC color quality",heif_encoder_set_lossy_quality(enc,color_quality));
    }
    size_t pn,dn,an,icn;
    uint8_t *p=load(root,main10?"yuv420p10le.raw":"rgb10le.raw",&pn),*d=load(root,"depth.u8",&dn);
    uint8_t *aux=load(root,"depth-auxC.bin",&an),*icc=load(root,"original.icc",&icn);
    validate(pn==(size_t)w*h*(main10?3:6) && dn==(size_t)dw*dh,"prepared layer dimensions mismatch");
    struct heif_image_handle *main=encode_color(ctx,enc,p,w,h,main10);
    if(main10) {
        check("reset original auxiliary image keyint",heif_encoder_set_parameter_string(enc,"x265:keyint","1"));
    }
    check("always preserve authored auxiliary depth exactly",heif_encoder_set_lossless(enc,1));
    struct heif_image_handle *dep=encode_depth(ctx,enc,d,dw,dh);
    check("set HEVC main",heif_context_set_primary_image(ctx,main));
    uint32_t mi=heif_image_handle_get_item_id(main),di=heif_image_handle_get_item_id(dep);
    check("attach exact original auxC depth property",heif_item_add_raw_property(ctx,di,heif_fourcc('a','u','x','C'),NULL,aux,an,0,NULL));
    check("bind depth auxl to primary",heif_context_add_item_reference(ctx,heif_fourcc('a','u','x','l'),di,mi));
    check("source ICC detached from public PQ",heif_context_add_generic_metadata(ctx,main,icc,(int)icn,"mime",MEDIA_ICC));
    size_t exif_len;uint8_t *exif=staged_capture(root,&exif_len);
    if(exif){
        validate(exif_len<=(size_t)INT_MAX,"capture EXIF is too large");
        check("attach standard Exif metadata",heif_context_add_exif_metadata(ctx,main,exif,(int)exif_len));
    }
    free(exif);
    check("write HEVC HEIF",heif_context_write_to_file(ctx,file));
    printf("libheif %s; encoder %s; wrote main=%u %dx%d, depth=%u %dx%d with native depth auxC and provenance ICC\n",
           heif_get_version(),heif_encoder_get_name(enc),mi,w,h,di,dw,dh);
    heif_image_handle_release(dep);heif_image_handle_release(main);heif_encoder_release(enc);
    heif_context_free(ctx);free(p);free(d);free(aux);free(icc);
}
static void read_archive(const char *root,const char *file,int w,int h,int dw,int dh,int color_quality,int main10){
    struct heif_context *ctx=heif_context_alloc();validate(ctx!=NULL,"cannot allocate source");
    heif_context_set_max_decoding_threads(ctx,2);
    check("fresh library read",heif_context_read_from_file(ctx,file,NULL));
    struct heif_image_handle *main=NULL,*depth=NULL;
    check("get primary",heif_context_get_primary_image_handle(ctx,&main));
    uint32_t mi=heif_image_handle_get_item_id(main),di=0,t=0;
    validate(heif_context_get_number_of_top_level_images(ctx)==1,"depth was exposed as top-level image");
    validate(heif_image_handle_get_width(main)==w && heif_image_handle_get_height(main)==h,"output colour size wrong");
    validate(heif_image_handle_get_luma_bits_per_pixel(main)==10 && heif_image_handle_get_chroma_bits_per_pixel(main)==10,
             "header is not 10-bit");
    validate(heif_item_get_item_type(ctx,mi)==heif_fourcc('h','v','c','1'),"not actual HEVC item");
    struct heif_color_profile_nclx *n=NULL;
    check("read stored PQ nclx",heif_image_handle_get_nclx_color_profile(main,&n));
    validate(n->color_primaries==(main10?9:12) && n->transfer_characteristics==16 &&
             n->matrix_coefficients==(main10?9:0) && n->full_range_flag==!main10,
             "incorrect public HDR profile");
    heif_nclx_color_profile_free(n);
    validate(heif_image_handle_get_number_of_depth_images(main)==1 &&
             heif_image_handle_get_list_of_depth_image_IDs(main,&di,1)==1,"not discoverable as actual depth");
    check("read depth handle",heif_image_handle_get_depth_image_handle(main,di,&depth));
    validate(heif_item_get_item_type(ctx,di)==heif_fourcc('h','v','c','1'),"not actual HEVC depth");
    heif_item_id *targets=NULL;
    validate(heif_context_get_item_references(ctx,di,0,&t,&targets)==1 && targets[0]==mi && t==heif_fourcc('a','u','x','l'),
       "depth auxl is not bound to this primary image");
    heif_release_item_references(ctx,&targets);
    const heif_depth_representation_info *representation=NULL;
    validate(heif_image_handle_get_depth_image_representation_info(main,di,&representation),
       "missing actual uniform disparity representation");
    validate(representation->depth_representation_type==1 && representation->has_d_min && representation->has_d_max,
       "source disparity type/range not preserved");
    validate(heif_image_handle_get_width(depth)==dw && heif_image_handle_get_height(depth)==dh,
       "output depth size wrong");
    struct heif_image *rgb=NULL,*dp=NULL;
    check("decode real HEVC 10-bit",heif_decode_image(main,&rgb,main10?heif_colorspace_YCbCr:heif_colorspace_RGB,
                                                              main10?heif_chroma_420:heif_chroma_444,NULL));
    const enum heif_channel rgb_planes[]={heif_channel_R,heif_channel_G,heif_channel_B};
    const enum heif_channel *out=main10?yuv_planes:rgb_planes;
    check("decode actual auxiliary HEVC",heif_decode_image(depth,&dp,heif_colorspace_monochrome,heif_chroma_monochrome,NULL));
    size_t pn,dn,icn;
    uint8_t *expected=load(root,main10?"yuv420p10le.raw":"rgb10le.raw",&pn),*dep=load(root,"depth.u8",&dn),*icc=load(root,"original.icc",&icn);
    uint32_t list[8];int count=heif_image_handle_get_list_of_metadata_block_IDs(main,"mime",list,8);
    int icc_ok=0;
    for(int i=0;i<count;i++){
        const char *ct=heif_image_handle_get_metadata_content_type(main,list[i]);
        size_t len=heif_image_handle_get_metadata_size(main,list[i]);
        if(ct && !strcmp(ct,MEDIA_ICC) && len==icn) {
            uint8_t *r=malloc(len);validate(r!=NULL,"cannot allocate profile");
            check("read provenance profile",heif_image_handle_get_metadata(main,list[i],r));
            icc_ok=memcmp(r,icc,len)==0;free(r);
        }
    }
    validate(icc_ok && count==1,"only the source ICC MIME item is expected (no source XMP)");
    size_t want_exif,got_exif;
    uint8_t *wanted=staged_capture(root,&want_exif),*actual=capture_tiff(main,&got_exif);
    validate(want_exif==got_exif && (!wanted || (actual && !memcmp(wanted,actual,want_exif))),
             "capture EXIF changed or violates export preference");
    fprintf(stderr,"capture TIFF bytes=%zu; XMP=0; provenance ICC retained\n",got_exif);
    free(wanted);free(actual);
    size_t different=0;int max_code=0,max_error=0;uint64_t abs_error=0;
    // libheif may expand decoded limited-range YUV to full range. Validate
    // Main10 shape/bit width here, but do not compare those codes directly.
    for(int c=0;c<3;c++){
        validate(heif_image_get_bits_per_pixel_range(rgb,out[c])==10,"colour loses 10-bit decoding");
        const int pw=main10 && c?w/2:w,ph=main10 && c?h/2:h;
        size_t stride=0;const uint8_t *p=heif_image_get_plane_readonly2(rgb,out[c],&stride);
        validate(p && stride>=2*(size_t)pw,"wrong decoded colour plane");
        if(main10) continue;
        for(int y=0;y<ph;y++){
            const uint16_t *row=(const uint16_t*)(p+y*stride);
            for(int x=0;x<pw;x++){
                size_t i=color_offset(main10,w,h,c,x,y);
                const uint16_t v=(uint16_t)expected[i] | (uint16_t)expected[i+1]<<8;
                const int delta=abs((int)row[x]-(int)v);
                if(delta) different++;
                if(delta>max_error) max_error=delta;
                abs_error+=(uint64_t)delta;
                if(row[x]>max_code)max_code=row[x];
            }
        }
    }
    size_t dstride=0,dif_depth=0;const uint8_t *dd=heif_image_get_plane_readonly2(dp,heif_channel_Y,&dstride);
    validate(dd && dstride>=(size_t)dw && heif_image_get_bits_per_pixel_range(dp,heif_channel_Y)==8,
             "depth bit width mismatch");
    for(int y=0;y<dh;y++)for(int x=0;x<dw;x++)if(dd[y*dstride+x]!=dep[(size_t)y*dw+x])dif_depth++;
    char changes[32]="null",maxcode[32]="null";
    if(!main10) {
        snprintf(changes,sizeof changes,"%zu",different);
        snprintf(maxcode,sizeof maxcode,"%d",max_code);
    }
    printf("{\"nativeColor\":[%d,%d,10],\"colorDifferencesAfter10BitQuantization\":%s,\"colorMaxCode\":%s,"
           "\"nativeDepth\":[%d,%d,8],\"depthDifferences\":%zu,\"depthRepresentationType\":%u,"
           "\"dMin\":%.10g,\"dMax\":%.10g,\"primaryID\":%u,\"depthID\":%u,\"sourceICCProvenanceExact\":true}\n",
           w,h,changes,maxcode,dw,dh,dif_depth,representation->depth_representation_type,
           representation->d_min,representation->d_max,mi,di);
    if(!main10) fprintf(stderr,"HEIC color quality mode=%s; maximum delta=%d; mean absolute delta=%.6f RGB10 codes\n",
            color_quality<0?"lossless":"numeric",max_error,(double)abs_error/(w*(double)h*3.0));
    validate((color_quality>=0 || different==0) && dif_depth==0,
             "lossless color or authored depth does not match exact prepared input");
    heif_depth_representation_info_free(representation);heif_image_release(rgb);heif_image_release(dp);
    heif_image_handle_release(main);heif_image_handle_release(depth);heif_context_free(ctx);
    free(expected);free(dep);free(icc);
}
static void write_sdr(const char *root,const char *file,int w,int h,int quality,int dw,int dh) {
    const heif_plugin_info *plugin=NULL;
    check("load official x265 bridge",heif_load_plugin(bridge_plugin,&plugin));
    struct heif_context *ctx=heif_context_alloc();
    validate(ctx!=NULL,"cannot allocate container");
    struct heif_encoder *enc=NULL;
    check("HEVC encoder",heif_context_get_encoder_for_format(ctx,heif_compression_HEVC,&enc));
    check("select SDR HEVC chroma",heif_encoder_set_parameter_string(enc,"chroma","420"));
    check("set export preset",heif_encoder_set_parameter_string(enc,"preset","ultrafast"));
    check("limit x265 pools",heif_encoder_set_parameter_string(enc,"x265:pools","none"));
    check("limit frame threads",heif_encoder_set_parameter_string(enc,"x265:frame-threads","2"));
    check("apply SDR HEIC quality",heif_encoder_set_lossy_quality(enc,quality));
    struct heif_image *img=NULL;
    check("create interleaved SDR image",heif_image_create(w,h,heif_colorspace_RGB,heif_chroma_interleaved_RGB,&img));
    check("allocate 8-bit RGB",heif_image_add_plane(img,heif_channel_interleaved,w,h,8));
    size_t stride=0,length=0;
    const size_t width=(size_t)w*3;
    uint8_t *plane=heif_image_get_plane2(img,heif_channel_interleaved,&stride);
    uint8_t *rgb=load(root,"rgb8.raw",&length);
    validate(plane && stride>=width && length==width*(size_t)h,"invalid SDR raster");
    for(int y=0;y<h;y++) memcpy(plane+y*stride,rgb+y*width,width);
    free(rgb);
    struct heif_color_profile_nclx *nclx=heif_nclx_color_profile_alloc();
    struct heif_encoding_options *opts=heif_encoding_options_alloc();
    validate(nclx && opts,"cannot create SDR color profile");
    check("sRGB primaries",heif_nclx_color_profile_set_color_primaries(nclx,1));
    check("sRGB transfer",heif_nclx_color_profile_set_transfer_characteristics(nclx,13));
    check("RGB matrix",heif_nclx_color_profile_set_matrix_coefficients(nclx,0));
    nclx->full_range_flag=1;
    check("attach SDR input profile",heif_image_set_nclx_color_profile(img,nclx));
    // Let libheif convert the full-range RGB to the declared HEVC YCbCr, not PQ.
    check("BT.709 YCbCr matrix",heif_nclx_color_profile_set_matrix_coefficients(nclx,1));
    opts->output_nclx_profile=nclx;
    opts->save_alpha_channel=0;
    struct heif_image_handle *main=NULL;
    check("encode SDR HEIF",heif_context_encode_image(ctx,img,enc,opts,&main));
    if(dw && dh) {
        size_t n,an;
        uint8_t *grid=load(root,"depth.u8",&n),*aux=load(root,"depth-auxC.bin",&an);
        validate(n==(size_t)dw*dh,"incorrect staged disparity dimensions");
        check("preserve lossless SDR depth",heif_encoder_set_lossless(enc,1));
        struct heif_image_handle *dep=encode_depth(ctx,enc,grid,dw,dh);
        check("set SDR primary",heif_context_set_primary_image(ctx,main));
        heif_item_id mi=heif_image_handle_get_item_id(main),di=heif_image_handle_get_item_id(dep);
        check("attach depth property",heif_item_add_raw_property(ctx,di,heif_fourcc('a','u','x','C'),NULL,aux,an,0,NULL));
        check("link disparity",heif_context_add_item_reference(ctx,heif_fourcc('a','u','x','l'),di,mi));
        heif_image_handle_release(dep);free(grid);free(aux);
    }
    size_t exif_len;uint8_t *exif=staged_capture(root,&exif_len);
    if(exif){
        validate(exif_len<=(size_t)INT_MAX,"capture EXIF is too large");
        check("attach SDR capture EXIF",heif_context_add_exif_metadata(ctx,main,exif,(int)exif_len));
    }
    free(exif);
    check("write SDR HEVC HEIF",heif_context_write_to_file(ctx,file));
    heif_image_handle_release(main);heif_image_release(img);heif_encoding_options_free(opts);
    heif_nclx_color_profile_free(nclx);heif_encoder_release(enc);heif_context_free(ctx);
}

static void read_sdr_depth(const char *root,const char *file,int w,int h,int dw,int dh) {
    struct heif_context *ctx=heif_context_alloc();
    validate(ctx!=NULL,"cannot read the output HEIF");
    check("read SDR container",heif_context_read_from_file(ctx,file,NULL));
    struct heif_image_handle *primary=NULL,*dep=NULL;
    check("read SDR primary",heif_context_get_primary_image_handle(ctx,&primary));
    validate(heif_image_handle_get_width(primary)==w && heif_image_handle_get_height(primary)==h &&
             heif_image_handle_get_luma_bits_per_pixel(primary)==8,"wrong SDR primary dimensions or bit depth");
    struct heif_color_profile_nclx *n=NULL;
    check("read SDR colour declaration",heif_image_handle_get_nclx_color_profile(primary,&n));
    validate(n->color_primaries==1 && n->transfer_characteristics==13 && n->matrix_coefficients==1,
             "incorrect public SDR profile");
    heif_nclx_color_profile_free(n);
    heif_item_id id;
    validate(heif_image_handle_get_number_of_depth_images(primary)==1 &&
             heif_image_handle_get_list_of_depth_image_IDs(primary,&id,1)==1,"missing associated SDR depth");
    check("read SDR depth item",heif_image_handle_get_depth_image_handle(primary,id,&dep));
    validate(heif_image_handle_get_width(dep)==dw && heif_image_handle_get_height(dep)==dh,"wrong SDR depth dimensions");
    struct heif_image *image=NULL;
    check("decode SDR depth",heif_decode_image(dep,&image,heif_colorspace_monochrome,heif_chroma_monochrome,NULL));
    size_t stride=0,num;
    const uint8_t *p=heif_image_get_plane_readonly2(image,heif_channel_Y,&stride);
    uint8_t *expected=load(root,"depth.u8",&num);
    validate(p && heif_image_get_bits_per_pixel_range(image,heif_channel_Y)==8 &&
             stride>=(size_t)dw && num==(size_t)dw*dh,"unreadable SDR disparity");
    for(int y=0;y<dh;y++) validate(!memcmp(p+y*stride,expected+(size_t)y*dw,dw),"SDR depth was altered");
    size_t nwant,ngot;
    uint8_t *wanted=staged_capture(root,&nwant),*got=capture_tiff(primary,&ngot);
    validate(nwant==ngot && (!wanted || (got && !memcmp(wanted,got,nwant))),"incorrect SDR capture EXIF");
    free(wanted);free(got);free(expected);
    heif_image_release(image);heif_image_handle_release(dep);heif_image_handle_release(primary);heif_context_free(ctx);
    printf("{\"nativeColor\":[%d,%d,8],\"nativeDepth\":[%d,%d,8],\"depthDifferences\":0}\n",w,h,dw,dh);
}

static int numeric_quality(const char *value) {
    char *end=NULL;
    long number=strtol(value,&end,10);
    validate(end!=value && !*end && number>=0 && number<=100,"invalid HEIF quality passed by export plan");
    return (int)number;
}

int main(int argc,char **argv){
    if(argc==4 && !strcmp(argv[1],"capture")){extract_capture(argv[2],argv[3]);return 0;}
    if(argc==8 && !strcmp(argv[1],"sdr")){
        bridge_plugin=argv[2];
        int w=atoi(argv[5]),h=atoi(argv[6]);
        validate(w>0 && h>0,"invalid SDR dimensions");
        write_sdr(argv[3],argv[4],w,h,numeric_quality(argv[7]),0,0);
        return 0;
    }
    if(argc==10 && (!strcmp(argv[1],"sdr-depth") || !strcmp(argv[1],"read-sdr-depth"))){
        bridge_plugin=argv[2];
        int w=atoi(argv[5]),h=atoi(argv[6]),dw=atoi(argv[7]),dh=atoi(argv[8]);
        validate(w>0 && h>0 && dw>0 && dh>0,"invalid SDR depth dimensions");
        if(!strcmp(argv[1],"sdr-depth"))write_sdr(argv[3],argv[4],w,h,numeric_quality(argv[9]),dw,dh);
        else read_sdr_depth(argv[3],argv[4],w,h,dw,dh);
        return 0;
    }
    validate(argc==11,"use write|read PLUGIN WORKDIR CONTAINER W H DEPTH_W DEPTH_H lossless|QUALITY p3-444|main10");
    int main10=!strcmp(argv[10],"main10");
    validate(main10 || !strcmp(argv[10],"p3-444"),"unknown color profile");
    int quality=strcmp(argv[9],"lossless")?numeric_quality(argv[9]):-1;
    bridge_plugin=argv[2];int w=atoi(argv[5]),h=atoi(argv[6]),dw=atoi(argv[7]),dh=atoi(argv[8]);
    validate(w>0 && h>0 && dw>0 && dh>0,"invalid dimensions");
    validate(!main10 || (!(w%2) && !(h%2) && quality>=0),"Main10 needs even dimensions and a numeric color quality");
    if(!strcmp(argv[1],"write"))write_archive(argv[3],argv[4],w,h,dw,dh,(int)quality,main10);
    else if(!strcmp(argv[1],"read"))read_archive(argv[3],argv[4],w,h,dw,dh,(int)quality,main10);
    else validate(0,"unknown operation");return 0;
}
