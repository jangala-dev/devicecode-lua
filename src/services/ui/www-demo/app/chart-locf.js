/** Chartist line interpolation: LOCF steps with <=2px rounded corners.
 * Curves are only at state transitions. Values are held horizontally until
 * the timestamp of the next observation (no fabricated historical readings).
 */
export function roundedLocf(SvgPath,{reverseHold=false}={}){
  return (coordinates,observations)=>{
    const path=new SvgPath();
    let previous=null;
    for(let i=0;i<coordinates.length/2;i++){
      const x=coordinates[2*i],y=coordinates[2*i+1];
      const value=observations[i]?.value;
      const measured=Number.isFinite(value?.y??value);
      if(!measured||!Number.isFinite(x)||!Number.isFinite(y)){
        if(previous&&Number.isFinite(x))path.line(x,previous.y);
        previous=null;continue;
      }
      if(!previous){path.move(x,y,false,observations[i]);}
      else if(y===previous.y){path.line(x,y,false,observations[i]);}
      else if(reverseHold){
        // After mirroring the horizontal axis, the newer observation is on
        // the left. The change belongs at THAT timestamp, never at the older
        // sample on the right. Round via SVG stroke joins, not interpolation.
        path.line(previous.x,y,false,observations[i]);
        path.line(x,y,false,observations[i]);
      }else{
        const width=Math.max(0,x-previous.x);
        const radius=Math.min(2,width*.18);
        if(radius>0.2){
          path.line(x-radius,previous.y);
          // Subtle corner easing, arriving at the new value *at* its timestamp.
          path.curve(x-radius*.45,previous.y,x,y,x,y,false,observations[i]);
        }else{
          path.line(x,previous.y);
          path.line(x,y,false,observations[i]);
        }
      }
      previous={x,y};
    }
    return path;
  };
}
